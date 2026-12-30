part of 'model_services.dart';

class _ServiceForm extends StatefulWidget {
  const _ServiceForm(
    this.book,
    this.profiles, {
    required this.testing,
    required this.service,
    required this.onCreated,
    required this.pull,
    required this.onPull,
    required this.models,
    required this.onSaved,
  });
  final Conversations book;
  final List<Profile> profiles;
  final bool testing, pull;
  final ModelService? service;
  final ValueChanged<String> onCreated;
  final VoidCallback onPull;
  final List<Widget> models;
  final VoidCallback onSaved;
  @override
  State<_ServiceForm> createState() => _ServiceFormState();
}

class _ServiceFormState extends State<_ServiceForm> {
  Conversations get book => widget.book;
  ModelService? get original => widget.profiles.firstOrNull ?? widget.service;
  @override
  void initState() {
    super.initState();
    if (widget.pull) {
      widget.onPull();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) chooseModels();
      });
    }
  }

  late ProviderPreset? preset = original == null
      ? ProviderPreset.deepseek
      : null;
  late final name = TextEditingController(
    text: original?.service ?? preset?.label,
  );
  late final address = TextEditingController(
    text: original?.url ?? preset?.url,
  );
  final key = TextEditingController();
  late ModelApi api = original?.providerApi ?? preset?.api ?? ModelApi.chat;
  bool reveal = false, running = false, remove = false;
  String? status;
  bool failed = false;
  bool choosing = false;
  ModelEndpoint? request;
  String get base => address.text.trim().replaceFirst(RegExp(r'/+$'), '');
  bool get local => base.startsWith('http://') && Profile.validUrl(base);
  bool get moved => original != null && base != original!.url;
  bool get dirty =>
      original == null ||
      moved ||
      name.text.trim() != original!.service ||
      key.text.isNotEmpty ||
      api != original!.providerApi;
  bool get busy => running || widget.testing;

  void selectPreset(ProviderPreset? next) {
    if (busy || preset == next) return;
    FocusScope.of(context).unfocus();
    change(() {
      key.clear();
      reveal = false;
      preset = next;
      name.text = next?.label ?? '';
      address.text = next?.url ?? '';
      api = next?.api ?? ModelApi.chat;
    });
  }

  Future<void> quickAdd() => run(() async {
    final selected = preset;
    if (selected == null ||
        original != null ||
        selected.url != base ||
        selected.api != api) {
      return;
    }
    FocusScope.of(context).unfocus();
    await save([selected.model]);
  });

  @override
  void dispose() {
    request?.cancel();
    for (final c in [name, address, key]) {
      c.dispose();
    }
    super.dispose();
  }

  void change([VoidCallback? apply]) => setState(() {
    apply?.call();
    status = null;
    failed = false;
  });
  void message(String text, {bool error = false}) {
    if (!error && mobileFeedback(context)) {
      showAppNotice(context, text);
      return;
    }
    setState(() {
      status = text;
      failed = error;
    });
  }

  void validate() {
    if (name.text.trim().isEmpty || name.text.trim().length > 50) {
      throw const FormatException('请输入 1 至 50 个字符的供应商名称');
    }
    if (!Profile.validUrl(base)) {
      throw const FormatException('请输入 HTTPS 地址，HTTP 仅支持本机回环地址');
    }
    if (!local && key.text.trim().isEmpty && (original == null || moved)) {
      throw FormatException(original == null ? '请填写 API Key' : '请重新填写 API Key');
    }
    if (!local &&
        key.text.isNotEmpty &&
        !RegExp(r'^[!-~]{1,4096}$').hasMatch(key.text.trim())) {
      throw const FormatException('API Key 格式错误');
    }
  }

  Future<void> run(Future<void> Function() work) async {
    if (busy) return;
    setState(() {
      running = true;
      status = null;
      failed = false;
    });
    try {
      await work();
    } on FormatException catch (e) {
      if (mounted) message(e.message, error: true);
    } catch (_) {
      if (mounted) {
        message(
          request == null ? '未能保存，请检查配置和本机存储空间' : '无法拉取模型，请检查地址和密钥，或手动添加',
          error: true,
        );
      }
    } finally {
      request = null;
      choosing = false;
      if (mounted) setState(() => running = false);
    }
  }

  Future<ModelEndpoint> endpoint() async {
    final p = original;
    final token = local
        ? 'abox-loopback'
        : key.text.trim().isNotEmpty
        ? key.text.trim()
        : await book.token(p!);
    if (token == null || token.isEmpty) {
      throw const FormatException('请填写 API Key');
    }
    if (p != null && !book.currentService(p)) {
      throw const FormatException('配置已变化，请重新选择供应商');
    }
    return ModelEndpoint(base, token, api);
  }

  Future<void> testConnection() => run(() async {
    validate();
    request = await endpoint();
    if (!mounted) return;
    final rows = await request!.list();
    if (mounted) message('连接正常 · 检测到 ${rows.length} 个模型');
  });

  Future<void> chooseModels({bool manual = false}) => run(() async {
    validate();
    final provider = original;
    final client = manual ? null : await endpoint();
    if (!mounted) return;
    FocusScope.of(context).unfocus();
    setState(() => choosing = true);
    final ids = await showModelPicker(
      context,
      endpoint: client,
      existing: widget.profiles.map((p) => p.model).toSet(),
    );
    if (!mounted || ids == null) return;
    if (provider != original ||
        provider != null && !book.currentService(provider)) {
      throw const FormatException('配置已变化，请重新选择供应商');
    }
    await save(ids);
  });

  List<String> affected() => [
    for (final id in book.agents.agents)
      if (widget.profiles.any((p) => book.agents.body(id)?['model'] == p.id))
        AgentSettings.label(book.agents.body(id)),
  ];
  Future<void> save([List<String> ids = const []]) async {
    validate();
    final old = original;
    if (old != null && !book.currentService(old)) {
      throw const FormatException('配置已变化，请重新选择供应商');
    }
    final token = local ? '' : key.text.trim();
    if (ids.isEmpty && old is! Profile) {
      final service = ModelService(
        name.text.trim(),
        base,
        api,
        id: moved ? null : old?.providerId,
      );
      await book.saveService(service, token, previous: moved ? null : old);
      if (moved) await book.deleteProvider(old!);
      if (!mounted) return;
      key.clear();
      if (old == null || moved) {
        widget.onCreated(service.providerId);
        pickSetting(context, service.providerId);
      } else {
        widget.onSaved();
        message('更改已保存');
      }
      return;
    }
    if (old is Profile && !moved && ids.isEmpty) {
      final next = Profile.read({
        ...old.toJson(),
        'provider_api': api.name,
        'service': name.text.trim(),
      });
      await book.put(next, token, previous: old, activate: false);
      if (!mounted) return;
      key.clear();
      widget.onSaved();
      message('更改已保存');
      return;
    }
    if (old != null && !moved && dirty) {
      throw const FormatException('请先保存供应商更改');
    }
    final batch = <Profile>[];
    for (final id in moved ? widget.profiles.map((p) => p.model) : ids) {
      if (!RegExp(r'^[!-~]{1,160}$').hasMatch(id)) {
        throw const FormatException('请输入有效的模型 ID');
      }
      if (!moved && widget.profiles.any((p) => p.model == id)) {
        throw const FormatException('已添加该模型');
      }
      final previous = moved
          ? widget.profiles.firstWhere((p) => p.model == id)
          : null;
      batch.add(
        Profile(
          previous?.label ??
              (id.split('/').last.isEmpty ? id : id.split('/').last)
                  .split('')
                  .take(50)
                  .join(),
          base,
          id,
          providerId: moved || old == null
              ? batch.firstOrNull?.providerId
              : old.providerId,
          providerLabel: name.text.trim(),
          providerApi: api,
          window: previous?.window ?? 262144,
          overrideApi: previous?.overrideApi,
        ),
      );
    }
    if (batch.isEmpty) throw const FormatException('请先添加模型');
    final replacing = moved;
    await book.addModels(batch, token);
    if (replacing) await book.deleteProvider(old!);
    if (!mounted) return;
    key.clear();
    widget.onSaved();
    if (mobileFeedback(context)) {
      showAppNotice(context, '已添加 ${batch.length} 个模型');
    }
    pickSetting(context, batch.first.providerId);
  }

  Widget field(
    String label,
    TextEditingController c, {
    String? hint,
    bool secret = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextField(
      key: ValueKey(label),
      controller: c,
      enabled: !busy,
      obscureText: secret && !reveal,
      autocorrect: false,
      enableSuggestions: false,
      onSubmitted: secret && preset != null ? (_) => quickAdd() : null,
      onChanged: (_) => change(() {
        if (c == address) {
          key.clear();
          reveal = false;
          preset = null;
        }
      }),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        suffixIcon: secret
            ? IconButton(
                tooltip: reveal ? '隐藏密钥' : '显示输入的密钥',
                onPressed: () => setState(() => reveal = !reveal),
                icon: Icon(
                  reveal
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 19,
                ),
              )
            : null,
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), c = theme.colorScheme, p = original;
    final selected = preset;
    final impacted = remove ? affected() : const <String>[];
    final manageable = !busy && (p == null || !dirty);
    return SettingsDetail(
      children: [
        SettingsHeading(
          p?.service ?? '新增供应商',
          p != null && dirty ? '有未保存的更改' : '',
          Icons.cloud_outlined,
          mark: p == null ? null : ProviderIcon(base, size: 30),
          switchId: p?.providerId,
          actions: [
            if (p != null)
              IconButton(
                tooltip: '删除供应商',
                onPressed: busy ? null : () => setState(() => remove = !remove),
                icon: Icon(Icons.delete_outline, color: c.error),
              ),
          ],
        ),
        if (remove && p != null) ...[
          Text('删除「${p.service}」？', style: theme.textTheme.titleLarge),
          const SizedBox(height: 12),
          Text('将移除服务地址、API Key 和 ${widget.profiles.length} 个模型。已保存的对话记录会保留。'),
          const SizedBox(height: 16),
          Text(
            impacted.isEmpty ? '没有智能体引用这项服务' : '受影响的智能体 · ${impacted.length}',
          ),
          for (final a in impacted)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(a),
              trailing: const Text('待设置'),
            ),
          if (impacted.isNotEmpty) const Text('删除后需为以上智能体重新选择模型。'),
          const SizedBox(height: 18),
          Wrap(
            spacing: 10,
            children: [
              OutlinedButton(
                onPressed: busy ? null : () => setState(() => remove = false),
                child: const Text('取消'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: c.error),
                onPressed: busy
                    ? null
                    : () => run(() async {
                        await book.deleteProvider(p);
                        if (context.mounted) pickSetting(context, null);
                      }),
                child: const Text('确认删除'),
              ),
            ],
          ),
        ] else ...[
          if (p == null) ...[
            _PresetChoices(selected, busy ? null : selectPreset),
            const SizedBox(height: 22),
          ],
          LayoutBuilder(
            builder: (context, b) {
              final label = field('供应商名称', name, hint: '例如 DeepSeek');
              final stacked =
                  b.maxWidth < 320 ||
                  MediaQuery.textScalerOf(context).scale(14) > 17;
              final protocol = Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: PickField<ModelApi>(
                  '接口协议',
                  api,
                  {for (final item in ModelApi.values) item: item.label},
                  busy
                      ? null
                      : (v) => change(() {
                          api = v;
                          preset = null;
                        }),
                  displayLabel: stacked || b.maxWidth >= 480
                      ? null
                      : switch (api) {
                          ModelApi.chat => 'OpenAI 兼容',
                          ModelApi.responses => 'Responses',
                          ModelApi.anthropic => 'Anthropic',
                        },
                ),
              );
              if (stacked) return Column(children: [label, protocol]);
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: label),
                  const SizedBox(width: 12),
                  Expanded(child: protocol),
                ],
              );
            },
          ),
          field('服务地址', address, hint: ProviderPreset.deepseek.url),
          if (moved)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Text(
                '地址已更改。请为新地址重新填写密钥。原有对话保留，关联智能体需重新选择模型。',
                style: TextStyle(color: c.error),
              ),
            ),
          if (!local)
            field(
              'API Key',
              key,
              secret: true,
              hint: p != null && !moved
                  ? '••••••••  留空沿用原密钥'
                  : selected == null
                  ? '输入 API Key'
                  : '输入 ${selected.label} API Key',
            ),
          if (selected != null) ...[
            Text('推荐模型 · ${selected.model}', style: theme.textTheme.titleSmall),
            const SizedBox(height: 10),
          ],
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              if (p == null)
                TextButton(
                  onPressed: busy ? null : () => pickSetting(context, null),
                  child: const Text('取消'),
                ),
              OutlinedButton(
                onPressed: busy ? null : testConnection,
                child: const Text('测试连接'),
              ),
              if (selected != null)
                FilledButton(
                  onPressed: busy || key.text.trim().isEmpty ? null : quickAdd,
                  child: const Text('快速添加'),
                )
              else
                FilledButton(
                  onPressed: busy || !dirty ? null : () => run(save),
                  child: Text(p == null ? '保存并拉取模型' : '保存更改'),
                ),
            ],
          ),
        ],
        if (running && !choosing) const LinearProgressIndicator(),
        if (status != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              status!,
              style: TextStyle(color: failed ? c.error : c.primary),
            ),
          ),
        if (!remove) ...[
          const Divider(height: 36),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            children: [
              Text(
                selected != null ? '其他模型' : '已添加模型 · ${widget.profiles.length}',
                style: theme.textTheme.titleMedium,
              ),
              Wrap(
                spacing: 4,
                children: [
                  TextButton.icon(
                    onPressed: !manageable
                        ? null
                        : () => chooseModels(manual: true),
                    icon: const Icon(Icons.add, size: 17),
                    label: const Text('手动添加'),
                  ),
                  if (p != null || selected != null)
                    OutlinedButton(
                      onPressed: manageable ? chooseModels : null,
                      child: const Text('拉取模型列表'),
                    ),
                ],
              ),
            ],
          ),
          if (widget.profiles.isNotEmpty) ...[
            const SizedBox(height: 16),
            LayoutBuilder(
              builder: (context, b) => b.maxWidth < 550
                  ? const Text('模型名称  ·  上下文窗口  ·  可用性')
                  : const Row(
                      children: [
                        Expanded(child: Text('模型名称')),
                        SizedBox(width: 120, child: Text('上下文窗口')),
                        SizedBox(
                          width: 196,
                          child: Center(child: Text('可用性与操作')),
                        ),
                      ],
                    ),
            ),
            IgnorePointer(
              ignoring: dirty || running,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: widget.models,
              ),
            ),
            const Text('检测会发送简短测试请求，可能消耗模型额度。'),
          ],
        ],
      ],
    );
  }
}

class _PresetChoices extends StatelessWidget {
  const _PresetChoices(this.selected, this.onSelect);
  final ProviderPreset? selected;
  final ValueChanged<ProviderPreset?>? onSelect;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, b) {
      final theme = Theme.of(context), c = theme.colorScheme;
      final minWidth = MediaQuery.textScalerOf(context).scale(13) * 7.5;
      final columns = b.maxWidth >= 6 * minWidth + 40
          ? 6
          : b.maxWidth >= 3 * minWidth + 16
          ? 3
          : 2;
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final item in [...ProviderPreset.values, null])
            SizedBox(
              width: (b.maxWidth - (columns - 1) * 8) / columns,
              child: Semantics(
                selected: selected == item,
                child: OutlinedButton(
                  onPressed: onSelect == null ? null : () => onSelect!(item),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: item == selected
                        ? c.primaryContainer.withValues(alpha: .5)
                        : null,
                    foregroundColor: item == selected ? c.primary : c.onSurface,
                    side: BorderSide(
                      color: item == selected ? c.primary : c.outlineVariant,
                    ),
                    padding: const EdgeInsets.symmetric(
                      vertical: 10,
                      horizontal: 4,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ProviderIcon(item?.url ?? '', size: 25),
                      const SizedBox(height: 5),
                      Text(
                        item?.label ?? '自定义',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}
