import 'package:material_ui/material_ui.dart';

import 'input_fields.dart';
import 'model_catalog.dart';
import 'settings_layout.dart';

/// No supplier changes until the user confirms the selection.
Future<List<String>?> showModelPicker(
  BuildContext context, {
  required Set<String> existing,
  ModelEndpoint? endpoint,
}) => Navigator.of(context).push(
  settingsEditor<List<String>>(
    context,
    width: endpoint == null ? 420 : 540,
    builder: (_) => _ModelPicker(existing, endpoint),
  ),
);

class _ModelPicker extends StatefulWidget {
  const _ModelPicker(this.existing, this.endpoint);
  final Set<String> existing;
  final ModelEndpoint? endpoint;

  @override
  State<_ModelPicker> createState() => _ModelPickerState();
}

class _ModelPickerState extends State<_ModelPicker> {
  late bool manual = widget.endpoint == null;
  late Future<List<String>> request = widget.endpoint!.list();
  final chosen = <String>{};
  String query = '', modelId = '';
  String? error;

  @override
  void dispose() {
    widget.endpoint?.cancel();
    super.dispose();
  }

  void submit() {
    final id = modelId.trim();
    if (!RegExp(r'^[!-~]{1,160}$').hasMatch(id)) {
      setState(() => error = '请输入有效的模型 ID');
    } else if (widget.existing.contains(id)) {
      setState(() => error = '已添加该模型');
    } else {
      Navigator.pop(context, [id]);
    }
  }

  Widget get cancel => TextButton(
    onPressed: () => Navigator.pop(context),
    child: const Text('取消'),
  );

  Widget manualForm() => SettingsForm(
    title: const Text('手动添加模型'),
    content: TextField(
      key: const ValueKey('manual-id'),
      autofocus: true,
      autocorrect: false,
      enableSuggestions: false,
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(
        labelText: '模型 ID',
        hintText: '输入模型 ID',
        errorText: error,
      ),
      onChanged: (v) => setState(() {
        modelId = v;
        error = null;
      }),
      onSubmitted: (_) => submit(),
    ),
    actions: [
      cancel,
      FilledButton(
        onPressed: modelId.trim().isEmpty ? null : submit,
        child: const Text('添加'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    if (manual) return manualForm();
    return FutureBuilder<List<String>>(
      future: request,
      builder: (context, snapshot) {
        final rows = snapshot.data;
        if (rows != null && rows.isNotEmpty) return catalog(rows);
        final loading = snapshot.connectionState != ConnectionState.done;
        return SettingsForm(
          title: const Text('模型列表'),
          content: loading
              ? const Row(
                  children: [
                    SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    SizedBox(width: 12),
                    Flexible(child: Text('正在拉取模型列表…')),
                  ],
                )
              : Text(
                  snapshot.hasError
                      ? '无法拉取模型，请检查地址和密钥，或手动添加。'
                      : '供应商没有返回可添加的模型。',
                ),
          actions: [
            cancel,
            if (!loading) ...[
              TextButton(
                onPressed: () {
                  final retry = widget.endpoint!.list();
                  setState(() {
                    request = retry;
                  });
                },
                child: const Text('重试'),
              ),
              FilledButton(
                onPressed: () => setState(() => manual = true),
                child: const Text('手动添加'),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget catalog(List<String> rows) {
    final values = query.isEmpty
        ? rows
        : rows.where((v) => v.toLowerCase().contains(query)).toList();
    final available = values
        .where((v) => !widget.existing.contains(v))
        .toList();
    final all = available.isNotEmpty && chosen.containsAll(available);
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, bounds) {
        final compact = bounds.maxHeight < 320;
        final tight = bounds.maxHeight < 200;
        final search = SearchInput(
          fieldKey: const ValueKey('catalog-search'),
          hint: '搜索模型',
          onChanged: (v) => setState(() => query = v.trim().toLowerCase()),
        );
        final actions = Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 6,
          children: [
            cancel,
            FilledButton(
              onPressed: chosen.isEmpty
                  ? null
                  : () => Navigator.pop(context, chosen.toList()),
              child: Text('添加所选模型 (${chosen.length})'),
            ),
          ],
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!compact)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                child: Text(
                  '模型列表 · ${rows.length}',
                  style: theme.textTheme.titleLarge,
                ),
              )
            else
              const SizedBox.shrink(),
            Padding(
              key: const ValueKey('model-search-bar'),
              padding: EdgeInsets.fromLTRB(16, compact ? 6 : 14, 16, 4),
              child: Row(
                children: [
                  Expanded(child: search),
                  if (tight && bounds.maxWidth > 490) actions,
                ],
              ),
            ),
            Flexible(
              child: ListView.builder(
                key: ValueKey(query),
                primary: false,
                shrinkWrap: true,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                itemCount: values.isEmpty ? 1 : values.length + 1,
                itemBuilder: (context, index) {
                  if (values.isEmpty) {
                    return const Padding(
                      padding: EdgeInsets.all(20),
                      child: Center(child: Text('没有找到匹配的模型')),
                    );
                  }
                  if (index == 0) {
                    return CheckboxListTile(
                      controlAffinity: ListTileControlAffinity.leading,
                      title: const Text('全选可添加项'),
                      value: all,
                      onChanged: available.isEmpty
                          ? null
                          : (v) => setState(() {
                              if (v == true) {
                                chosen.addAll(available);
                              } else {
                                chosen.removeAll(available);
                              }
                            }),
                    );
                  }
                  final id = values[index - 1];
                  final added = widget.existing.contains(id);
                  return CheckboxListTile(
                    key: ValueKey('catalog-$id'),
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(id),
                    secondary: added ? const Text('已添加') : null,
                    value: added || chosen.contains(id),
                    onChanged: added
                        ? null
                        : (v) => setState(() {
                            if (v == true) {
                              chosen.add(id);
                            } else {
                              chosen.remove(id);
                            }
                          }),
                  );
                },
              ),
            ),
            if (!tight || bounds.maxWidth <= 490) ...[
              const Divider(height: 1),
              Padding(
                padding: EdgeInsets.all(compact ? 4 : 12),
                child: actions,
              ),
            ],
          ],
        );
      },
    );
  }
}
