import 'package:material_ui/material_ui.dart';

InputDecorationThemeData inputTheme(ColorScheme colors) {
  final dark = colors.brightness == Brightness.dark;
  OutlineInputBorder outline(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: color, width: width),
      );
  return InputDecorationThemeData(
    filled: true,
    fillColor: Color.alphaBlend(
      colors.onSurface.withValues(alpha: dark ? .045 : .025),
      colors.surface,
    ),
    hoverColor: colors.primary.withValues(alpha: .04),
    contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 15),
    border: outline(colors.outlineVariant),
    enabledBorder: outline(
      Color.alphaBlend(
        colors.onSurface.withValues(alpha: .075),
        colors.outlineVariant,
      ),
    ),
    focusedBorder: outline(colors.primary, 1.6),
    errorBorder: outline(colors.error),
    focusedErrorBorder: outline(colors.error, 1.6),
    disabledBorder: outline(colors.outlineVariant.withValues(alpha: .55)),
    hintStyle: TextStyle(
      color: colors.onSurfaceVariant.withValues(alpha: .82),
      fontSize: 14,
    ),
    labelStyle: TextStyle(color: colors.onSurfaceVariant, fontSize: 14),
    helperStyle: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
    helperMaxLines: 3,
    errorMaxLines: 3,
    prefixIconColor: colors.onSurfaceVariant,
    suffixIconColor: colors.onSurfaceVariant,
  );
}

/// Local searches update on edit. Remote folders only search on submit.
class SearchInput extends StatefulWidget {
  const SearchInput({
    super.key,
    this.fieldKey,
    required this.hint,
    this.controller,
    this.focusNode,
    this.initialValue = '',
    this.autofocus = false,
    this.enabled = true,
    this.onChanged,
    this.onSubmitted,
    this.trailing,
  });
  final Key? fieldKey;
  final String hint, initialValue;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final bool enabled, autofocus;
  final ValueChanged<String>? onChanged, onSubmitted;
  final Widget? trailing;

  @override
  State<SearchInput> createState() => _SearchInputState();
}

class _SearchInputState extends State<SearchInput> {
  TextEditingController? _local;
  TextEditingController get controller =>
      widget.controller ??
      (_local ??= TextEditingController(text: widget.initialValue));

  @override
  void dispose() {
    _local?.dispose();
    super.dispose();
  }

  void clear() {
    controller.clear();
    widget.onChanged?.call('');
    if (widget.onChanged == null) widget.onSubmitted?.call('');
  }

  @override
  Widget build(BuildContext context) => TextField(
    key: widget.fieldKey,
    controller: controller,
    focusNode: widget.focusNode,
    autofocus: widget.autofocus,
    enabled: widget.enabled,
    textInputAction: TextInputAction.search,
    onSubmitted: widget.onSubmitted,
    onChanged: widget.onChanged,
    style: const TextStyle(fontSize: 14),
    decoration: InputDecoration(
      hintText: widget.hint,
      hintMaxLines: 1,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
      prefixIconConstraints: const BoxConstraints.tightFor(
        width: 40,
        height: 44,
      ),
      prefixIcon: widget.onChanged == null && widget.onSubmitted != null
          ? IconButton(
              tooltip: '搜索文件',
              onPressed: widget.enabled
                  ? () => widget.onSubmitted!(controller.text)
                  : null,
              icon: const Icon(Icons.search, size: 19),
            )
          : const Icon(Icons.search, size: 19),
      suffixIconConstraints: const BoxConstraints(minHeight: 40),
      suffixIcon: ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (_, value, child) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (value.text.isNotEmpty)
              IconButton(
                tooltip: '清空搜索',
                onPressed: widget.enabled ? clear : null,
                icon: const Icon(Icons.close_rounded, size: 17),
                visualDensity: VisualDensity.compact,
              ),
            ?child,
            const SizedBox(width: 4),
          ],
        ),
        child: widget.trailing,
      ),
    ),
  );
}
