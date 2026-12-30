import 'package:material_ui/material_ui.dart';

import 'conversations.dart';

/// Only templates. A saved provider keeps its own name, protocol and models.
enum ProviderPreset {
  deepseek('DeepSeek', 'https://api.deepseek.com', 'deepseek-flash'),
  qwen(
    '通义千问',
    'https://dashscope.aliyuncs.com/compatible-mode/v1',
    'qwen-plus',
  ),
  kimi('Kimi', 'https://api.moonshot.cn/v1', 'kimi-k3.1-pro'),
  openai(
    'OpenAI',
    'https://api.openai.com/v1',
    'gpt-5.4-mini',
    ModelApi.responses,
  ),
  anthropic(
    'Anthropic',
    'https://api.anthropic.com',
    'claude-haiku-5-5',
    ModelApi.anthropic,
  );

  const ProviderPreset(
    this.label,
    this.url,
    this.model, [
    this.api = ModelApi.chat,
  ]);
  final String label, url, model;
  final ModelApi api;

  // A custom proxy may have the same display name or model as a vendor.
  static ProviderPreset? identify(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443) {
      return null;
    }
    return values.where((p) => Uri.parse(p.url).host == uri.host).firstOrNull;
  }
}

class ProviderIcon extends StatelessWidget {
  const ProviderIcon(this.url, {super.key, this.size = 22});
  final String url;
  final double size;

  @override
  Widget build(BuildContext context) {
    final preset = ProviderPreset.identify(url);
    if (preset == null) return Icon(Icons.tune_rounded, size: size);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tint = dark
        ? switch (preset) {
            ProviderPreset.deepseek => const Color(0xff80aaff),
            ProviderPreset.qwen => const Color(0xffa8a1ff),
            _ => null,
          }
        : null;
    return Image.asset(
      'assets/providers/${preset.name}${dark && tint == null ? '-dark' : ''}.png',
      color: tint,
      width: size,
      height: size,
      cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).ceil(),
      excludeFromSemantics: true,
    );
  }
}
