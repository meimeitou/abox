import 'mobile_picker.dart';

import 'package:material_ui/material_ui.dart';

import 'input_fields.dart';

/// Keep navigation state outside the detail views. Device refreshes can update
/// the selected record without changing the route or leaving a stale peer.
class SettingsScope extends InheritedWidget {
  const SettingsScope({
    super.key,
    required this.selection,
    required this.pick,
    required this.wide,
    required super.child,
  });
  final String? selection;
  final ValueChanged<String?> pick;
  final bool wide;
  static SettingsScope? of(BuildContext c) =>
      c.dependOnInheritedWidgetOfExactType<SettingsScope>();
  @override
  bool updateShouldNotify(SettingsScope old) =>
      selection != old.selection || wide != old.wide;
}

class SettingItem {
  const SettingItem(
    this.id,
    this.name,
    this.subtitle,
    this.icon, {
    this.tag = '',
    this.search = '',
    this.color = 0,
    this.mark,
  });
  final String id, name, subtitle, tag, search;
  final IconData icon;
  final Widget? mark;
  final int color;
}

class SettingIcon extends StatelessWidget {
  const SettingIcon(
    this.icon, {
    super.key,
    this.color = 0,
    this.size = 42,
    this.mark,
  });
  final IconData icon;
  final Widget? mark;
  final int color;
  final double size;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    final tint = [
      c.primary,
      const Color(0xff507cc1),
      const Color(0xffb27826),
      const Color(0xff9268c5),
    ][color % 4];
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: mark == null ? tint.withValues(alpha: .12) : c.surfaceContainer,
        borderRadius: BorderRadius.circular(size * .29),
      ),
      child: mark != null
          ? Center(child: mark)
          : Icon(
              icon,
              size: size * .53,
              color: c.brightness == Brightness.dark
                  ? Color.lerp(tint, Colors.white, .45)
                  : tint,
            ),
    );
  }
}

class SettingsBrowser extends StatefulWidget {
  const SettingsBrowser({
    super.key,
    required this.title,
    required this.search,
    required this.items,
    required this.detail,
    required this.empty,
    this.create,
    this.createId,

    this.footer = const [],
    this.onSelect,
    this.switchTitle,
  });
  final String title, search, empty;
  final String? switchTitle;
  final List<SettingItem> items;
  final Widget Function(String id) detail;
  final Widget? create;
  final String? createId;

  final List<Widget> footer;
  final ValueChanged<String>? onSelect;
  @override
  State<SettingsBrowser> createState() => _BrowserState();
}

void pickSetting(BuildContext context, String? id) {
  final browser = context.findAncestorStateOfType<_BrowserState>();
  browser?.search.clear();
  browser?.select(id);
}

class _BrowserState extends State<SettingsBrowser> {
  final search = TextEditingController();
  String? local;
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  void select(String? id) {
    final scope = SettingsScope.of(context);
    if (scope != null) {
      scope.pick(id);
    } else {
      setState(() => local = id);
    }
    if (id != null) widget.onSelect?.call(id);
  }

  Future<void> switchItem(String active) async {
    final id = await pickOne<String>(context, widget.switchTitle!, [
      for (final item in widget.items)
        PickItem(
          item.id,
          item.name,
          item.icon,
          mark: item.mark,
          detail: [
            item.subtitle,
            if (item.tag.isNotEmpty) item.tag,
          ].join(' · '),
        ),
    ], selected: active);
    if (!mounted ||
        id == null ||
        id == active ||
        !widget.items.any((i) => i.id == id)) {
      return;
    }
    search.clear();
    select(id);
  }

  @override
  Widget build(BuildContext context) {
    final scope = SettingsScope.of(context);
    final wide = scope?.wide ?? MediaQuery.sizeOf(context).width >= 800;
    final query = search.text.trim().toLowerCase();
    final items = widget.items
        .where(
          (v) => '${v.name} ${v.subtitle} ${v.search}'.toLowerCase().contains(
            query,
          ),
        )
        .toList();
    final picked = scope?.selection ?? local;
    final active =
        (picked != null && picked == widget.createId) ||
            items.any((v) => v.id == picked)
        ? picked
        : wide
        ? items.firstOrNull?.id
        : null;
    final theme = Theme.of(context), c = theme.colorScheme;
    final list = ListView(
      padding: const EdgeInsets.fromLTRB(16, 22, 16, 24),
      children: [
        SearchInput(
          controller: search,
          hint: widget.search,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: Text(
                '${widget.title} · ${items.length}',
                style: theme.textTheme.bodySmall,
              ),
            ),
            if (widget.createId != null)
              TextButton.icon(
                icon: const Icon(Icons.add, size: 17),
                label: const Text('新增供应商'),
                onPressed: () {
                  search.clear();
                  select(widget.createId!);
                },
              ),
            ?widget.create,
          ],
        ),
        const SizedBox(height: 8),
        for (final v in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Material(
              color: v.id == active
                  ? c.primary.withValues(alpha: .10)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                key: ValueKey('settings-${v.id}'),
                contentPadding: EdgeInsets.symmetric(horizontal: wide ? 11 : 5),
                horizontalTitleGap: 12,
                minTileHeight: 76,
                leading: SettingIcon(v.icon, color: v.color, mark: v.mark),
                title: Row(
                  children: [
                    Flexible(
                      child: Text(
                        v.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: v.id == active ? c.primary : null,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (v.tag.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(left: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: c.primary.withValues(alpha: .11),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          v.tag,
                          style: TextStyle(color: c.primary, fontSize: 11),
                        ),
                      ),
                  ],
                ),
                subtitle: Text(
                  v.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
                trailing: wide
                    ? null
                    : const Icon(Icons.chevron_right, size: 18),
                onTap: () {
                  FocusScope.of(context).unfocus();
                  select(v.id);
                },
              ),
            ),
          ),
        if (items.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Text(
              query.isEmpty ? widget.empty : '没有找到匹配项',
              textAlign: TextAlign.center,
            ),
          ),
        if (widget.footer.isNotEmpty) ...[
          const Divider(height: 28),
          ...widget.footer,
        ],
      ],
    );
    final detail = active == null
        ? Center(
            child: Text(
              items.isEmpty && query.isNotEmpty ? '没有找到匹配项' : widget.empty,
            ),
          )
        : KeyedSubtree(key: ValueKey(active), child: widget.detail(active));
    if (!wide) {
      if (active == null) return list;
      if (scope != null) return detail;
      return Column(
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: BackButton(onPressed: () => setState(() => local = null)),
          ),
          Expanded(child: detail),
        ],
      );
    }
    return Row(
      children: [
        SizedBox(
          width: (MediaQuery.sizeOf(context).width * .22).clamp(260, 330),
          child: list,
        ),
        const VerticalDivider(width: 1),
        Expanded(child: detail),
      ],
    );
  }
}

class SettingsDetail extends StatelessWidget {
  const SettingsDetail({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, b) => Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 920),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            b.maxWidth < 600 ? 18 : 36,
            26,
            b.maxWidth < 600 ? 18 : 36,
            44,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    ),
  );
}

class SettingsHeading extends StatelessWidget {
  const SettingsHeading(
    this.title,
    this.subtitle,
    this.icon, {
    super.key,
    this.actions = const [],
    this.switchId,
    this.color = 0,
    this.mark,
  });
  final String title, subtitle;
  final Widget? mark;
  final IconData icon;
  final List<Widget> actions;
  final String? switchId;
  final int color;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, b) {
      final compact =
          b.maxWidth < 510 &&
          !(actions.length == 1 && actions.first is IconButton);
      final t = Theme.of(context).textTheme;
      final browser = context.findAncestorStateOfType<_BrowserState>();
      final canSwitch =
          browser?.widget.switchTitle != null &&
          switchId != null &&
          phoneLayout(context);
      final tools = Wrap(
        spacing: 5,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: actions,
      );
      return Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                SettingIcon(
                  icon,
                  size: compact ? 46 : 56,
                  color: color,
                  mark: mark,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (canSwitch)
                        InkWell(
                          onTap: () => browser!.switchItem(switchId!),
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  title,
                                  style: t.titleLarge?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const Icon(Icons.expand_more),
                            ],
                          ),
                        )
                      else
                        Text(
                          title,
                          style: t.titleLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      if (subtitle.isNotEmpty)
                        Text(subtitle, style: t.bodySmall),
                    ],
                  ),
                ),
                if (!compact) tools,
              ],
            ),
            if (compact && actions.isNotEmpty) ...[
              const SizedBox(height: 12),
              tools,
            ],
          ],
        ),
      );
    },
  );
}

class SettingsTabs extends StatelessWidget {
  const SettingsTabs(this.labels, this.current, this.choose, {super.key});
  final List<String> labels;
  final int current;
  final ValueChanged<int> choose;
  @override
  Widget build(BuildContext context) => DefaultTabController(
    key: ValueKey(current),
    length: labels.length,
    initialIndex: current,
    child: TabBar(
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      onTap: choose,
      tabs: [for (final label in labels) Tab(text: label)],
    ),
  );
}

DialogRoute<T> settingsEditor<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  double width = 560,
}) => DialogRoute<T>(
  context: context,
  barrierDismissible: false,
  builder: (ctx) => Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    backgroundColor: Theme.of(ctx).colorScheme.surface,
    constraints: BoxConstraints(maxWidth: width, maxHeight: 760),
    child: Builder(builder: builder),
  ),
);

class SettingsForm extends StatelessWidget {
  const SettingsForm({
    super.key,
    required this.title,
    required this.content,
    required this.actions,
  });
  final Widget title, content;
  final List<Widget> actions;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) {
      final tight = size.maxHeight < 270;
      final header = Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
        child: DefaultTextStyle(
          style: Theme.of(context).textTheme.titleLarge!,
          child: title,
        ),
      );
      final fields = Padding(
        key: const ValueKey('settings-fields'),
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
        child: content,
      );
      final footer = Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 6,
          runSpacing: 4,
          children: actions,
        ),
      );
      // Keep the field subtree mounted as the keyboard resizes the dialog.
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!tight) header else const SizedBox.shrink(),
          Flexible(
            key: const ValueKey('settings-scroll'),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (tight) header else const SizedBox.shrink(),
                  fields,
                  if (tight) footer,
                ],
              ),
            ),
          ),
          if (!tight) ...[const Divider(height: 1), footer],
        ],
      );
    },
  );
}
