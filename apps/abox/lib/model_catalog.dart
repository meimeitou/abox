import 'dart:convert';
import 'dart:io';

import 'conversations.dart';

class ModelEndpoint {
  ModelEndpoint(this.base, this.key, this.api) {
    if (!Profile.validUrl(base) ||
        !RegExp(r'^[!-~]{1,4096}$').hasMatch(key) ||
        (base.startsWith('http:') && key != 'abox-loopback')) {
      throw const FormatException();
    }
  }
  final String base, key;
  final ModelApi api;
  HttpClient? _client;
  void cancel() {
    _client?.close(force: true);
  }

  Future<Map> _request(String path, [Map? body]) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    _client = client;
    Future<Map> run() async {
      final req = await client.openUrl(
        body == null ? 'GET' : 'POST',
        Uri.parse('${api.root(base)}/$path'),
      );
      req.followRedirects = false;
      if (api == ModelApi.anthropic) {
        req.headers.set('x-api-key', key);
        req.headers.set('anthropic-version', '2023-06-01');
      } else {
        req.headers.set('Authorization', 'Bearer $key');
      }
      req.headers.set('Accept', 'application/json');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode(body)));
      }
      final r = await req.close();
      if (r.statusCode != 200) throw HttpException('HTTP ${r.statusCode}');
      final bytes = <int>[];
      await for (final b in r) {
        if (bytes.length + b.length > 2097152) throw const FormatException();
        bytes.addAll(b);
      }
      return jsonDecode(utf8.decode(bytes)) as Map;
    }

    try {
      return await run().timeout(const Duration(seconds: 30));
    } finally {
      client.close(force: true);
      _client = null;
    }
  }

  Future<List<String>> list() async {
    final result = <String>{};
    var path = 'models';
    while (true) {
      final data = await _request(path);
      final old = result.length;
      for (final row in data['data'] as List) {
        final id = row['id'];
        if (id is String && RegExp(r'^[!-~]{1,160}$').hasMatch(id)) {
          result.add(id);
        }
      }
      if (data['has_more'] != true || api != ModelApi.anthropic) break;
      if (old == result.length ||
          result.length >= 10000 ||
          data['last_id'] is! String) {
        throw const FormatException();
      }
      path = 'models?after_id=${Uri.encodeQueryComponent(data['last_id'])}';
    }
    return result.toList()..sort();
  }

  Future<String> check(String model) async {
    const prompt = 'Reply only OK';
    try {
      final r = await _request(api.path, {
        'model': model,
        'stream': false,
        if (api == ModelApi.responses) ...{
          'input': prompt,
          'max_output_tokens': 64,
          'store': false,
        } else ...{
          'messages': [
            {'role': 'user', 'content': prompt},
          ],
          'max_tokens': 64,
        },
      });
      final parts = switch (api) {
        ModelApi.chat => [r['choices'][0]['message']['content']],
        ModelApi.anthropic => [for (final item in r['content']) item['text']],
        ModelApi.responses => [
          for (final out in r['output'])
            if (out['type'] == 'message')
              for (final item in out['content']) item['text'],
        ],
      };
      return parts.whereType<String>().any((s) => s.trim().isNotEmpty)
          ? '可用'
          : '无文本';
    } on HttpException catch (e) {
      return switch (e.message) {
        'HTTP 401' || 'HTTP 403' => '无权限',
        'HTTP 429' => '限流',
        _ => '检测失败',
      };
    } catch (_) {
      return '检测失败';
    }
  }
}
