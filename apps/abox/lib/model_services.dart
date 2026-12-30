import 'mobile_picker.dart';
import 'settings_layout.dart';
import 'model_catalog.dart';
import 'model_picker.dart';
import 'provider_preset.dart';

import 'package:material_ui/material_ui.dart';

import 'app_notice.dart';

import 'conversations.dart';
part 'model_settings.dart';

class ProviderManager extends StatefulWidget {
  const ProviderManager(this.book, {super.key});
  final Conversations book;
  @override
  State<ProviderManager> createState() => _Providers();
}

class _Providers extends State<ProviderManager> {
  Conversations get book => widget.book;
  final checks = <String, String>{};
  ModelEndpoint? request;
  bool testing = false;
  @override
  void dispose() {
    request?.cancel();
    super.dispose();
  }

  Future<void> check(List<Profile> profiles) async {
    if (testing) return;
    setState(() => testing = true);
    try {
      for (final p in profiles) {
        if (!mounted || book.find(p.id) != p) break;
        setState(() => checks[p.id] = '检测中');
        var status = '检测失败';
        try {
          final token = await book.token(p);
          if (!mounted) return;
          if (book.find(p.id) != p) {
            checks.remove(p.id);
            break;
          }
          if (token == null || token.isEmpty) {
            status = '缺少密钥';
          } else {
            request = ModelEndpoint(p.url, token, p.api);
            status = await request!.check(p.model);
          }
        } catch (_) {
          status = '检测失败';
        }
        if (!mounted) return;
        setState(() {
          if (book.find(p.id) == p) {
            checks[p.id] = status;
          } else {
            checks.remove(p.id);
          }
        });
      }
    } finally {
      if (mounted) setState(() => testing = false);
    }
  }

  Future<void> changeWindow(Profile p, int? value) async {
    if (value == null || value == p.window || book.find(p.id) != p) return;
    try {
      await book.put(
        Profile.read({...p.toJson(), 'window_size': value}),
        '',
        previous: p,
        activate: false,
      );
      if (mounted) SettingsScope.of(context)?.pick(p.providerId);
    } catch (_) {
      if (mounted) {
        showAppNotice(context, '无法保存上下文窗口');
      }
    }
  }

  String? removing, pullAfterSave;
  Widget model(Profile p) {
    if (removing == p.id) {
      return Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('移除「${p.label}」？'),
          TextButton(
            onPressed: () => setState(() => removing = null),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: testing
                ? null
                : () async {
                    try {
                      await book.deleteProfile(p, keepProvider: true);
                      if (mounted) setState(() => removing = null);
                    } catch (_) {
                      if (mounted) {
                        showAppNotice(context, '无法移除模型');
                      }
                    }
                  },
            child: const Text('确认移除'),
          ),
        ],
      );
    }
    final status = checks[p.id] ?? '未检测';
    final window = phoneLayout(context)
        ? PickField<int>(
            '上下文窗口大小',
            p.window,
            Profile.windows,
            testing ? null : (v) => changeWindow(p, v),
            compact: true,
          )
        : DropdownButton<int>(
            value: p.window,
            items: [
              for (final e in Profile.windows.entries)
                DropdownMenuItem(value: e.key, child: Text(e.value)),
            ],
            onChanged: testing ? null : (v) => changeWindow(p, v),
          );
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          status,
          style: TextStyle(
            fontSize: 13,
            color: status == '可用'
                ? Theme.of(context).colorScheme.primary
                : null,
          ),
        ),
        TextButton(
          onPressed: testing ? null : () => check([p]),
          child: const Text('检测'),
        ),
        IconButton(
          tooltip: '移除模型',
          icon: const Icon(Icons.remove_circle_outline, size: 18),
          onPressed: testing ? null : () => setState(() => removing = p.id),
        ),
      ],
    );
    final name = Row(
      children: [
        IconButton(
          tooltip: '设为默认模型',
          icon: Icon(
            book.defaultId == p.id ? Icons.star : Icons.star_border,
            size: 20,
          ),
          onPressed: () => book.setDefault(p),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                p.label,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text(
                [
                  if (p.label != p.model) p.model,
                  if (p.api != p.providerApi) p.api.label,
                ].join(' · '),
                style: Theme.of(context).textTheme.bodySmall,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: LayoutBuilder(
        builder: (context, b) => b.maxWidth < 550
            ? Column(
                children: [
                  name,
                  Wrap(
                    spacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [window, actions],
                  ),
                ],
              )
            : Row(
                children: [
                  Expanded(child: name),
                  SizedBox(
                    width: 120,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: window,
                    ),
                  ),
                  SizedBox(
                    width: 196,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: actions,
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: book,
    builder: (context, _) {
      final groups = <String, List<Profile>>{};
      final preferred = book.find(book.defaultId);
      if (preferred != null) groups[preferred.providerId] = [];
      for (final p in book.profiles) {
        (groups[p.providerId] ??= []).add(p);
      }
      final services = <ModelService>[
        for (final group in groups.values) group.first,
        ...book.emptyServices.values,
      ];
      return SettingsBrowser(
        title: '模型供应商',
        switchTitle: '选择模型服务商',
        search: '搜索供应商或模型',
        empty: '暂无供应商',
        createId: 'new',
        items: [
          for (final p in services)
            SettingItem(
              p.providerId,
              p.service,
              p.providerApi.label,
              Icons.tune_rounded,
              mark: ProviderIcon(p.url, size: 25),
              search:
                  groups[p.providerId]
                      ?.map((m) => '${m.label} ${m.model}')
                      .join(' ') ??
                  '',
            ),
        ],

        detail: (id) {
          final list = groups[id] ?? <Profile>[];
          return _ServiceForm(
            book,
            list,
            service: book.emptyServices[id],
            onCreated: (newId) {
              pullAfterSave = newId;
            },
            pull: pullAfterSave == id,
            onPull: () => pullAfterSave = null,
            testing: testing,
            onSaved: () => setState(checks.clear),
            models: [
              for (final p in list) ...[model(p), const Divider(height: 1)],
              if (list.isNotEmpty)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: testing ? null : () => check(list),
                    icon: const Icon(Icons.fact_check_outlined, size: 16),
                    label: const Text('全部检测'),
                  ),
                ),
            ],
          );
        },
      );
    },
  );
}
