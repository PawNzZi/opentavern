import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

class LLMException implements Exception {
  LLMException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// Direct client-side model access. The app is single-user and local-only, so
/// the API key never leaves the device except in the request to the provider.
class LLMClient {
  /// [onUsage]：服务商返回真实 token 用量时回调（OpenAI 的 usage 字段、
  /// Claude 的 message_start/message_delta、Gemini 的 usageMetadata）。
  /// 并非所有兼容网关都支持，调用方需要保留本地估算兜底。
  /// [shouldAbort]：流式传输中轮询，返回 true 时立即停止消费并关闭连接
  /// （真正的请求级取消，而不是只在块之间检查）。
  Stream<String> stream({
    required AppSettings settings,
    required List<Map<String, dynamic>> messages,
    void Function(int inputTokens, int outputTokens)? onUsage,
    bool Function()? shouldAbort,
    void Function(String? finishReason)? onFinish,
  }) async* {
    final api = settings.api;
    if (api.baseUrl.trim().isEmpty || api.model.trim().isEmpty) {
      throw LLMException('请先在设置中填写 API 地址与模型');
    }
    Stream<String> source;
    switch (api.provider) {
      case 'anthropic':
        source = _anthropic(api, messages,
            onUsage: onUsage, shouldAbort: shouldAbort, onFinish: onFinish);
      case 'gemini':
        source = _gemini(api, messages,
            onUsage: onUsage, shouldAbort: shouldAbort, onFinish: onFinish);
      default:
        // openai / deepseek / openrouter / suixiang / custom 都走 OpenAI 兼容协议。
        source = _openAI(api, messages,
            onUsage: onUsage, shouldAbort: shouldAbort, onFinish: onFinish);
    }
    if (api.streaming) {
      yield* source;
    } else {
      final buffer = StringBuffer();
      await for (final chunk in source) {
        buffer.write(chunk);
      }
      yield buffer.toString();
    }
  }

  /// Fetches the model ids exposed by the current provider.
  ///
  /// This is used by the connection screen so the model field can be a picker
  /// instead of a free-form input. Providers that do not expose a list endpoint
  /// throw a readable [LLMException].
  Future<List<String>> fetchModels(APISettings api) async {
    if (api.baseUrl.trim().isEmpty) {
      throw LLMException('请先填写 API 地址');
    }
    final client = http.Client();
    try {
      switch (api.provider) {
        case 'anthropic':
          if (api.apiKey.trim().isEmpty) {
            throw LLMException('Claude 需要先填写 API Key');
          }
          var root = _trim(api.baseUrl);
          if (root.endsWith('/v1/messages')) root = root.substring(0, root.length - 12);
          final uri = Uri.parse(
            root.endsWith('/v1') ? '$root/models' : '$root/v1/models',
          );
          final response = await client.get(
            uri,
            headers: {
              'x-api-key': api.apiKey.trim(),
              'anthropic-version': '2023-06-01',
            },
          ).timeout(const Duration(seconds: 20));
          if (response.statusCode < 200 || response.statusCode >= 300) {
            throw LLMException(
              _errorText(response.body, response.statusCode),
              statusCode: response.statusCode,
            );
          }
          final decoded = _tryJson(response.body);
          final data = decoded?['data'];
          return [
            if (data is List)
              for (final item in data.whereType<Map>())
                if ((item['id'] ?? '').toString().trim().isNotEmpty)
                  item['id'].toString(),
          ];
        case 'gemini':
          if (api.apiKey.trim().isEmpty) {
            throw LLMException('Gemini 需要先填写 API Key');
          }
          var root = _trim(api.baseUrl);
          if (root.endsWith('/models')) root = root.substring(0, root.length - 7);
          final uri = Uri.parse(
            '$root/models?key=${Uri.encodeQueryComponent(api.apiKey.trim())}',
          );
          final response = await client
              .get(uri)
              .timeout(const Duration(seconds: 20));
          if (response.statusCode < 200 || response.statusCode >= 300) {
            throw LLMException(
              _errorText(response.body, response.statusCode),
              statusCode: response.statusCode,
            );
          }
          final decoded = _tryJson(response.body);
          final models = decoded?['models'];
          return [
            if (models is List)
              for (final item in models.whereType<Map>())
                if ((item['name'] ?? '').toString().trim().isNotEmpty)
                  item['name'].toString().replaceFirst('models/', ''),
          ];
        case 'ollama':
          throw LLMException('Ollama 已移除，请改用其他服务商');
        default:
          if (api.apiKey.trim().isEmpty) {
            throw LLMException('请先填写 API Key');
          }
          var root = _trim(api.baseUrl);
          if (root.endsWith('/chat/completions')) {
            root = root.substring(0, root.length - 17);
          }
          final uri = Uri.parse(
            root.endsWith('/models') ? root : '$root/models',
          );
          final response = await client.get(
            uri,
            headers: {
              'Authorization': 'Bearer ${api.apiKey.trim()}',
              'Content-Type': 'application/json',
            },
          ).timeout(const Duration(seconds: 20));
          if (response.statusCode < 200 || response.statusCode >= 300) {
            throw LLMException(
              _errorText(response.body, response.statusCode),
              statusCode: response.statusCode,
            );
          }
          final decoded = _tryJson(response.body);
          final data = decoded?['data'];
          return [
            if (data is List)
              for (final item in data.whereType<Map>())
                if ((item['id'] ?? '').toString().trim().isNotEmpty)
                  item['id'].toString(),
          ];
      }
    } on TimeoutException {
      throw LLMException('获取模型列表超时，请检查网络或 API 地址');
    } finally {
      client.close();
    }
  }

  Stream<String> _openAI(
    APISettings api,
    List<Map<String, dynamic>> messages, {
    void Function(int inputTokens, int outputTokens)? onUsage,
    bool Function()? shouldAbort,
    void Function(String? finishReason)? onFinish,
  }) async* {
    final client = http.Client();
    try {
      final base = _trim(api.baseUrl);
      final uri = Uri.parse(
        base.endsWith('/chat/completions') ? base : '$base/chat/completions',
      );
      final request = http.Request('POST', uri)
        ..headers.addAll({
          'Content-Type': 'application/json',
          if (api.apiKey.trim().isNotEmpty)
            'Authorization': 'Bearer ${api.apiKey.trim()}',
        })
        ..body = jsonEncode({
          'model': api.model,
          'messages': [
            for (final message in messages)
              {
                'role': message['role'],
                'content': _openAIContent(message['content']),
              },
          ],
          'temperature': api.temperature,
          'max_tokens': api.maxTokens,
          'stream': true,
          // 只要调用方要真实用量才加：部分自建网关不认识该字段会 400。
          if (onUsage != null)
            'stream_options': {'include_usage': true},
        });
      if (shouldAbort != null && shouldAbort()) return;
      final response = await client.send(request);
      if (shouldAbort != null && shouldAbort()) return;
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final body = await response.stream.bytesToString();
        throw LLMException(
          _errorText(body, response.statusCode),
          statusCode: response.statusCode,
        );
      }
      await for (final line in response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        if (shouldAbort != null && shouldAbort()) return;
        final trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue;
        final data = trimmed.substring(5).trim();
        if (data == '[DONE]') break;
        final decoded = _tryJson(data);
        // usage 只出现在最后一块（choices 为空），必须放在 choices 检查之前。
        final usage = decoded?['usage'];
        if (usage is Map && onUsage != null) {
          final input = (usage['prompt_tokens'] as num?)?.toInt() ?? 0;
          final output = (usage['completion_tokens'] as num?)?.toInt() ?? 0;
          if (input > 0 || output > 0) onUsage(input, output);
        }
        final choices = decoded?['choices'];
        if (choices is! List || choices.isEmpty) continue;
        final choice = choices.first;
        final reason = choice is Map ? choice['finish_reason'] : null;
        if (reason is String && reason.isNotEmpty) {
          onFinish?.call(reason);
        }
        final delta = choice is Map ? choice['delta'] : null;
        final content = delta is Map ? delta['content'] : null;
        if (content is String && content.isNotEmpty) yield content;
      }
    } finally {
      client.close();
    }
  }

  Stream<String> _anthropic(
    APISettings api,
    List<Map<String, dynamic>> messages, {
    void Function(int inputTokens, int outputTokens)? onUsage,
    bool Function()? shouldAbort,
    void Function(String? finishReason)? onFinish,
  }) async* {
    if (api.apiKey.trim().isEmpty) {
      throw LLMException('Claude 需要在设置中填写 API Key');
    }
    final client = http.Client();
    try {
      final base = _trim(api.baseUrl);
      final uri = Uri.parse(
        base.endsWith('/v1/messages') ? base : '$base/v1/messages',
      );
      String? system;
      final bodyMessages = <Map<String, dynamic>>[];
      for (final message in messages) {
        if (message['role'] == 'system') {
          system = '${system ?? ''}\n${message['content']}'.trim();
        } else {
          bodyMessages.add({
            'role': message['role'],
            'content': _anthropicContent(message['content']),
          });
        }
      }
      final request = http.Request('POST', uri)
        ..headers.addAll({
          'Content-Type': 'application/json',
          'x-api-key': api.apiKey.trim(),
          'anthropic-version': '2023-06-01',
        })
        ..body = jsonEncode({
          'model': api.model,
          'max_tokens': api.maxTokens,
          'temperature': api.temperature,
          if (system != null && system.isNotEmpty) 'system': system,
          'messages': bodyMessages,
          'stream': true,
        });
      if (shouldAbort != null && shouldAbort()) return;
      final response = await client.send(request);
      if (shouldAbort != null && shouldAbort()) return;
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final body = await response.stream.bytesToString();
        throw LLMException(
          _errorText(body, response.statusCode),
          statusCode: response.statusCode,
        );
      }
      var inputTokens = 0;
      var outputTokens = 0;
      await for (final line in response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        if (shouldAbort != null && shouldAbort()) return;
        final trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue;
        final decoded = _tryJson(trimmed.substring(5).trim());
        if (decoded == null) continue;
        final type = decoded['type'];
        if (type == 'message_start') {
          final message = decoded['message'];
          final usage = message is Map ? message['usage'] : null;
          if (usage is Map) {
            inputTokens = (usage['input_tokens'] as num?)?.toInt() ?? 0;
          }
        } else if (type == 'message_delta') {
          final usage = decoded['usage'];
          if (usage is Map) {
            final out = (usage['output_tokens'] as num?)?.toInt() ?? 0;
            if (out > 0) outputTokens = out;
          }
          final delta = decoded['delta'];
          final stop = delta is Map ? delta['stop_reason'] : null;
          if (stop is String && stop.isNotEmpty) onFinish?.call(stop);
        } else if (type == 'content_block_delta') {
          final delta = decoded['delta'];
          final text = delta is Map ? delta['text'] : null;
          if (text is String && text.isNotEmpty) yield text;
        }
      }
      if (onUsage != null && (inputTokens > 0 || outputTokens > 0)) {
        onUsage(inputTokens, outputTokens);
      }
    } finally {
      client.close();
    }
  }

  Stream<String> _gemini(
    APISettings api,
    List<Map<String, dynamic>> messages, {
    void Function(int inputTokens, int outputTokens)? onUsage,
    bool Function()? shouldAbort,
    void Function(String? finishReason)? onFinish,
  }) async* {
    if (api.apiKey.trim().isEmpty) {
      throw LLMException('Gemini 需要在设置中填写 API Key');
    }
    final client = http.Client();
    try {
      final base = _trim(api.baseUrl);
      String? system;
      final contents = <Map<String, dynamic>>[];
      for (final message in messages) {
        if (message['role'] == 'system') {
          system = '${system ?? ''}\n${message['content']}'.trim();
          continue;
        }
        contents.add({
          'role': message['role'] == 'assistant' ? 'model' : 'user',
          'parts': _geminiParts(message['content']),
        });
      }
      final uri = Uri.parse(
        '$base/models/${Uri.encodeComponent(api.model)}:streamGenerateContent'
        '?alt=sse&key=${Uri.encodeQueryComponent(api.apiKey.trim())}',
      );
      final request = http.Request('POST', uri)
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode({
          'contents': contents,
          if (system != null && system.isNotEmpty)
            'systemInstruction': {
              'parts': [
                {'text': system},
              ],
            },
          'generationConfig': {
            'temperature': api.temperature,
            'maxOutputTokens': api.maxTokens,
          },
        });
      if (shouldAbort != null && shouldAbort()) return;
      final response = await client.send(request);
      if (shouldAbort != null && shouldAbort()) return;
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final body = await response.stream.bytesToString();
        throw LLMException(
          _errorText(body, response.statusCode),
          statusCode: response.statusCode,
        );
      }
      var inputTokens = 0;
      var outputTokens = 0;
      await for (final line in response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        if (shouldAbort != null && shouldAbort()) return;
        final trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue;
        final decoded = _tryJson(trimmed.substring(5).trim());
        if (decoded == null) continue;
        final usage = decoded['usageMetadata'];
        if (usage is Map) {
          final inTok = (usage['promptTokenCount'] as num?)?.toInt() ?? 0;
          final outTok = (usage['candidatesTokenCount'] as num?)?.toInt() ?? 0;
          if (inTok > 0) inputTokens = inTok;
          if (outTok > 0) outputTokens = outTok;
        }
        final candidates = decoded['candidates'];
        if (candidates is! List || candidates.isEmpty) continue;
        final candidate = candidates.first;
        final finish = candidate is Map ? candidate['finishReason'] : null;
        if (finish is String && finish.isNotEmpty) {
          // Gemini 用 MAX_TOKENS 表示被输出上限截断，统一映射成 max_tokens。
          onFinish?.call(finish.toUpperCase() == 'MAX_TOKENS' ? 'max_tokens' : finish);
        }
        final content = candidate is Map ? candidate['content'] : null;
        final parts = content is Map ? content['parts'] : null;
        if (parts is List) {
          for (final part in parts.whereType<Map>()) {
            final text = part['text'];
            if (text is String && text.isNotEmpty) yield text;
          }
        }
      }
      if (onUsage != null && (inputTokens > 0 || outputTokens > 0)) {
        onUsage(inputTokens, outputTokens);
      }
    } finally {
      client.close();
    }
  }

  dynamic _openAIContent(dynamic content) {
    if (content is String) return content;
    if (content is List) {
      return [
        for (final part in content.whereType<Map>())
          if (part['type'] == 'image')
            {
              'type': 'image_url',
              'image_url': {
                'url': 'data:${part['mime']};base64,${part['base64']}',
              },
            }
          else
            {'type': 'text', 'text': part['text'] ?? ''},
      ];
    }
    return content?.toString() ?? '';
  }

  List<Map<String, dynamic>> _anthropicContent(dynamic content) {
    if (content is String) return [{'type': 'text', 'text': content}];
    if (content is List) {
      return [
        for (final part in content.whereType<Map>())
          if (part['type'] == 'image')
            {
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': part['mime'] ?? 'image/png',
                'data': part['base64'] ?? '',
              },
            }
          else
            {'type': 'text', 'text': part['text'] ?? ''},
      ];
    }
    return [{'type': 'text', 'text': content?.toString() ?? ''}];
  }

  List<Map<String, dynamic>> _geminiParts(dynamic content) {
    if (content is String) return [{'text': content}];
    if (content is List) {
      return [
        for (final part in content.whereType<Map>())
          if (part['type'] == 'image')
            {
              'inlineData': {
                'mimeType': part['mime'] ?? 'image/png',
                'data': part['base64'] ?? '',
              },
            }
          else
            {'text': part['text'] ?? ''},
      ];
    }
    return [{'text': content?.toString() ?? ''}];
  }

  String _trim(String value) {
    var base = value.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    return base;
  }

  Map<String, dynamic>? _tryJson(String text) {
    try {
      final decoded = jsonDecode(text);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  String _errorText(String body, int status) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map) {
        final error = decoded['error'];
        if (error is Map && error['message'] != null) {
          return '${error['message']} (HTTP $status)';
        }
        if (decoded['message'] != null) {
          return '${decoded['message']} (HTTP $status)';
        }
      }
    } catch (_) {}
    final trimmed = body.trim();
    if (trimmed.isEmpty) return '请求失败 (HTTP $status)';
    return trimmed.length > 240
        ? '${trimmed.substring(0, 240)}… (HTTP $status)'
        : '$trimmed (HTTP $status)';
  }
}
