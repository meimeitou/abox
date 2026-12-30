import 'dart:async';

import 'mobile_picker.dart';
import 'tool_registry.dart';
import 'lan.dart';

import 'package:material_ui/material_ui.dart';

Future<Access?> reviewTool(
  BuildContext context,
  String peer,
  bool Function() valid, [
  String detail = "",
  ToolSpec? scope,
  String? limited,
  String? acceptLabel,
  bool ongoing = false,
  bool changes = false,
  String? title,
]) async {
  ModalRoute<dynamic>? dialog;
  final check = Timer.periodic(const Duration(milliseconds: 250), (_) {
    final route = dialog;
    if (route != null && route.isActive && !valid()) {
      route.navigator?.removeRoute(route);
    }
  });
  try {
    final ok = await pickerPanel<Access>(
      null,
      context,
      title ?? (scope == null ? '远程工具审批' : '允许${scope.title}？'),
      Builder(
        builder: (context) {
          dialog = ModalRoute.of(context);
          final source = DeviceNames.text(peer);
          return Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '来自已配对设备 $source',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                Text(
                  '核对编号 · ${shortId(peer)}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (ongoing || changes)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      [
                        if (ongoing) '到期前可重复执行',
                        if (changes) '将写入来源目录',
                      ].join(' · '),
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
                Text(
                  detail.isNotEmpty ? detail : '查询本机系统类型和当前 Unix 时间，并发给对方及其模型。',
                ),
                if (limited != null || scope != null) ...[
                  const SizedBox(height: 10),
                  Text(limited ?? '本次连接允许后，${scope!.disclosure}断开即失效。'),
                ],
                const SizedBox(height: 10),
                Text(
                  '60 秒未响应将拒绝',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (limited != null)
                  ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    title: const Text('长期授权'),
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(context, Access.always),
                        child: const Text('始终允许此范围'),
                      ),
                    ],
                  ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('拒绝请求'),
                    ),
                    if (scope != null)
                      TextButton(
                        onPressed: () => Navigator.pop(context, Access.session),
                        child: const Text('本次连接允许'),
                      ),
                    FilledButton(
                      onPressed: () => Navigator.pop(context, Access.ask),
                      child: Text(acceptLabel ?? '允许一次'),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
    return ok != null &&
            valid() &&
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed
        ? ok
        : null;
  } finally {
    check.cancel();
  }
}

// Incoming file invitations and tool approvals share one scope selector.
// The caller rechecks the session, policy and foreground after the route closes.
enum ReceiveDecision { reject, once, session, all }

Future<ReceiveDecision?> reviewReceipt(
  BuildContext context,
  Transfer t, {
  required bool session,
  required bool internet,
}) {
  var choice = ReceiveDecision.once;
  return pickerPanel<ReceiveDecision>(
    null,
    context,
    '允许接收文件吗？',
    StatefulBuilder(
      builder: (ctx, update) {
        final c = Theme.of(ctx).colorScheme;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: c.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.devices, color: c.primary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '${DeviceNames.text(t.peer)} → 本机',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text('${t.name} · ${sizeText(t.size)}'),
                    const SizedBox(height: 6),
                    Text(
                      '保存到 ABox 收件箱。${t.directory ? "同名目录保留两份。" : ""}${internet ? "可能使用蜂窝流量。" : ""}',
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              for (final (scope, label) in [
                (ReceiveDecision.once, '仅允许本次任务'),
                if (session) ...[
                  (ReceiveDecision.session, '本次连接允许接收文件'),
                  (ReceiveDecision.all, '本次连接允许全部操作'),
                ],
              ])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  onTap: () => update(() => choice = scope),
                  selected: choice == scope,
                  leading: Icon(
                    choice == scope
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                  ),
                  title: Text(label),
                ),
              if (choice == ReceiveDecision.all)
                Text(
                  '允许此设备使用已开放的授权目录、剪贴板、设备信息等工具。不会启用已禁止的权限，修改原件和长期自动化仍需确认。断开连接后失效。',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonal(
                      onPressed: () =>
                          Navigator.pop(ctx, ReceiveDecision.reject),
                      child: const Text('拒绝'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      onPressed: () => Navigator.pop(ctx, choice),
                      child: Text(switch (choice) {
                        ReceiveDecision.once => '允许一次',
                        ReceiveDecision.all => '确认本次全部允许',
                        _ => '允许并继续',
                      }),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    ),
  );
}
