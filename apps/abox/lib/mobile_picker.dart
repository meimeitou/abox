import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';

import 'conversations.dart';
import 'provider_preset.dart';

bool phoneLayout(BuildContext context) =>
    Platform.isIOS ||
    Platform.isAndroid ||
    MediaQuery.sizeOf(context).width < 800;

Future<T?> phonePanel<T>(BuildContext context, String title, Widget content) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
    ),
    builder: (ctx) {
      final theme = Theme.of(ctx);
      final keyboard = MediaQuery.viewInsetsOf(ctx).bottom;
      return Padding(
        padding: EdgeInsets.only(bottom: keyboard),
        child: SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: (MediaQuery.sizeOf(ctx).height - keyboard) * .94,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(top: 10, bottom: 4),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.outlineVariant,
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 12, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          style: theme.textTheme.titleLarge?.copyWith(
                            fontSize: 19,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton.filledTonal(
                        tooltip: '关闭',
                        onPressed: () => Navigator.pop(ctx),
                        style: IconButton.styleFrom(
                          backgroundColor:
                              theme.colorScheme.surfaceContainerLow,
                          minimumSize: const Size.square(32),
                        ),
                        icon: const Icon(Icons.close, size: 18),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 16),
                    child: content,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class PickItem<T> {
  const PickItem(
    this.value,
    this.label,
    this.icon, {
    this.detail = '',
    this.group = '',
    this.enabled = true,
    this.online = false,
    this.mark,
  });
  final T value;
  final String label, detail, group;
  final IconData icon;
  final Widget? mark;
  final bool enabled, online;
}

Future<T?> pickOne<T>(
  BuildContext context,
  String title,
  List<PickItem<T>> items, {
  T? selected,
  GlobalKey? anchor,
  Widget? before,
  Widget? after,
}) {
  return pickerPanel<T>(
    anchor,
    context,
    title,
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ?before,
        for (final (i, item) in items.indexed) ...[
          if (item.group.isNotEmpty &&
              (i == 0 || items[i - 1].group != item.group))
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 14, 6, 6),
              child: Text(
                item.group,
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
          _PickRow<T>(item, selected == item.value),
        ],
        ?after,
      ],
    ),
  );
}

class _PickRow<T> extends StatelessWidget {
  const _PickRow(this.item, this.selected);
  final PickItem<T> item;
  final bool selected;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), c = theme.colorScheme;
    final ink = selected ? c.primary : c.onSurface;
    return Semantics(
      selected: selected,
      button: true,
      enabled: item.enabled,
      child: Opacity(
        opacity: item.enabled ? 1 : .62,
        child: Material(
          color: selected ? c.primaryContainer : Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: item.enabled
                ? () => Navigator.pop(context, item.value)
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13),
              child: Row(
                children: [
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: selected ? c.surface : c.surfaceContainerLow,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: item.mark != null
                            ? Center(child: item.mark)
                            : Icon(
                                item.icon,
                                color: selected ? ink : c.onSurfaceVariant,
                                size: 21,
                              ),
                      ),
                      if (item.online)
                        Positioned(
                          bottom: -1,
                          right: -1,
                          child: Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: const Color(0xff10ac81),
                              border: Border.all(color: c.surface, width: 2),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.label,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                            color: ink,
                          ),
                        ),
                        if (item.detail.isNotEmpty) ...[
                          const SizedBox(height: 3),
                          Text(
                            item.detail,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: c.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (selected) ...[
                    const SizedBox(width: 8),
                    Icon(Icons.check_rounded, color: c.primary, size: 21),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Rect? _anchorRect(GlobalKey? anchor) {
  final box = anchor?.currentContext?.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  final point = box.localToGlobal(Offset.zero);
  return point.isFinite ? point & box.size : null;
}

// The same choices live in a sheet on phones and in a menu next to
// the invoking control on a desktop. Layout uses the actual menu height.
class _PickerPosition extends SingleChildLayoutDelegate {
  _PickerPosition(this.rect, this.end);
  final Rect rect;
  final bool end;
  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final size = constraints.biggest;
    final above = rect.top - 18;
    final below = size.height - rect.bottom - 18;
    return BoxConstraints.tightFor(
      width: (size.width - 24).clamp(1.0, 346.0),
    ).copyWith(maxHeight: (above > below ? above : below).clamp(100.0, 660.0));
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final x = end ? rect.right - childSize.width : rect.left;
    final y = rect.bottom + 6 + childSize.height <= size.height - 10
        ? rect.bottom + 6
        : rect.top - 6 - childSize.height;
    return Offset(
      x.clamp(10.0, size.width - childSize.width - 10),
      y.clamp(10.0, size.height - childSize.height - 10),
    );
  }

  @override
  bool shouldRelayout(_PickerPosition oldDelegate) =>
      oldDelegate.rect != rect || end != oldDelegate.end;
}

Future<T?> pickerPanel<T>(
  GlobalKey? anchor,
  BuildContext context,
  String title,
  Widget content, {
  bool end = false,
}) {
  if (phoneLayout(context)) return phonePanel<T>(context, title, content);
  final rect = _anchorRect(anchor);
  var position = rect;
  var windowSize = MediaQuery.sizeOf(context);
  return showDialog<T>(
    context: context,
    useSafeArea: false,
    barrierColor: rect == null ? null : Colors.transparent,
    builder: (ctx) {
      final menu = Material(
        color: Theme.of(ctx).colorScheme.surface,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: Theme.of(ctx).colorScheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 2, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: Theme.of(ctx).textTheme.titleMedium,
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.pop(ctx),
                      icon: const Icon(Icons.close, size: 17),
                    ),
                  ],
                ),
              ),
              Flexible(child: SingleChildScrollView(child: content)),
            ],
          ),
        ),
      );
      return rect == null
          ? Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 400,
                  maxHeight: MediaQuery.sizeOf(ctx).height * .85,
                ),
                child: menu,
              ),
            )
          : StatefulBuilder(
              builder: (context, refresh) {
                final size = MediaQuery.sizeOf(context);
                if (size != windowSize) {
                  windowSize = size;
                  // Wait until the underlying toolbar has adopted its new size.
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (!context.mounted) return;
                    final next = _anchorRect(anchor);
                    if (next != null && next != position) {
                      refresh(() => position = next);
                    }
                  });
                }
                return CustomSingleChildLayout(
                  delegate: _PickerPosition(position!, end),
                  child: menu,
                );
              },
            );
    },
  );
}

Future<String?> pickModel(
  BuildContext context,
  List<Profile> profiles,
  String? selected, {
  Widget? after,
  GlobalKey? anchor,
}) => pickerPanel<String>(
  anchor,
  context,
  '切换模型',
  _ModelChoices(profiles, selected, after),
  end: true,
);

class _ModelChoices extends StatefulWidget {
  const _ModelChoices(this.profiles, this.selected, this.after);
  final List<Profile> profiles;
  final String? selected;
  final Widget? after;
  @override
  State<_ModelChoices> createState() => _ModelChoicesState();
}

class _ModelChoicesState extends State<_ModelChoices> {
  String query = '', provider = '';
  bool chooseProvider = false;
  final search = TextEditingController();
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<Profile>>{};
    for (final p in widget.profiles) {
      (groups[p.providerId] ??= []).add(p);
    }
    final c = Theme.of(context).colorScheme;
    if (chooseProvider) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            onTap: () => setState(() => chooseProvider = false),
            leading: const Icon(Icons.arrow_back),
            title: const Text('选择模型服务商'),
          ),
          for (final id in ['', ...groups.keys])
            ListTile(
              onTap: () => setState(() {
                provider = id;
                chooseProvider = false;
              }),
              selected: id == provider,
              selectedTileColor: c.primaryContainer,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              leading: id.isEmpty
                  ? const Icon(Icons.layers_outlined)
                  : ProviderIcon(groups[id]!.first.url),
              title: Text(id.isEmpty ? '全部服务商' : groups[id]!.first.service),
              subtitle: Text(
                '${groups[id]?.length ?? widget.profiles.length} 个模型',
              ),
              trailing: provider == id ? const Icon(Icons.check) : null,
            ),
        ],
      );
    }
    final shown = widget.profiles
        .where(
          (p) =>
              (provider == '' || p.providerId == provider) &&
              [
                p.label,
                p.model,
                p.service,
              ].any((value) => value.toLowerCase().contains(query)),
        )
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.profiles.length > 3)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: TextField(
              controller: search,
              onChanged: (v) => setState(() => query = v.trim().toLowerCase()),
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: '搜索模型',
                isDense: true,
              ),
            ),
          ),
        if (groups.length > 1)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => chooseProvider = true),
              icon: groups[provider] == null
                  ? const Icon(Icons.layers_outlined, size: 18)
                  : ProviderIcon(groups[provider]!.first.url, size: 18),
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(groups[provider]?.first.service ?? '全部服务商'),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.keyboard_arrow_down, size: 18),
                ],
              ),
            ),
          ),
        for (final id in shown.map((p) => p.providerId).toSet()) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 4),
            child: Row(
              children: [
                ProviderIcon(groups[id]!.first.url, size: 17),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    groups[id]!.first.service,
                    style: Theme.of(context).textTheme.labelMedium
                        ?.copyWith(color: c.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
          for (final p in shown.where((p) => p.providerId == id))
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 14),
              dense: !phoneLayout(context),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              selectedTileColor: c.primaryContainer,
              selected: p.id == widget.selected,
              title: Wrap(
                spacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    p.label,
                    style: const TextStyle(
                      fontWeight: FontWeight.w500,
                      fontSize: 15,
                    ),
                  ),
                  Text(
                    p.id.startsWith('service/')
                        ? '共享'
                        : Profile.windows[p.window] ?? '',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
              trailing: p.id == widget.selected
                  ? const Icon(Icons.check, size: 20)
                  : null,
              onTap: () => Navigator.pop(context, p.id),
            ),
        ],
        if (shown.isEmpty)
          const Padding(padding: EdgeInsets.all(16), child: Text('没有匹配的模型')),
        if (widget.after != null) const Divider(),
        ?widget.after,
      ],
    );
  }
}

class PickField<T> extends StatelessWidget {
  const PickField(
    this.title,
    this.value,
    this.options,
    this.onChanged, {
    super.key,
    this.helper,
    this.displayLabel,
    this.compact = false,
  });
  final String title;
  final String? helper, displayLabel;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T>? onChanged;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    Future<void> open() async {
      final next = await pickOne<T>(context, title, [
        for (final e in options.entries)
          PickItem(e.key, e.value, Icons.tune_rounded),
      ], selected: value);
      if (context.mounted && next != null && next != value) {
        onChanged?.call(next);
      }
    }

    final label = Text(displayLabel ?? options[value] ?? title);
    if (compact) {
      return TextButton(
        onPressed: onChanged == null ? null : open,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [label, const Icon(Icons.expand_more, size: 18)],
        ),
      );
    }
    return InkWell(
      onTap: onChanged == null ? null : open,
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: title,
          helperText: helper,
          enabled: onChanged != null,
          suffixIcon: const Icon(Icons.expand_more),
        ),
        child: label,
      ),
    );
  }
}
