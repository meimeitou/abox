import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'conversations.dart';
import 'directories.dart' show folderRows, visibleName;
import 'chat.dart' show sheet, option;
import 'app_notice.dart';

const _kinds = {'model': '模型', 'knowledge': '知识库', 'web': '网页预览'};
const _icons = {
  'model': Icons.auto_awesome_outlined,
  'knowledge': Icons.menu_book_outlined,
  'web': Icons.web_outlined,
};

Future<void> readService(
  BuildContext context,
  Conversations book,
  Json entry, {
  ValueChanged<String>? quote,
}) async {
  final knowledge = entry['kind'] == 'knowledge';
  final peer = entry['peer'], id = entry['id'];
  final session = book.agents.mesh.online[peer]?.session;
  final title = book.services.title(entry);
  var input = '';
  Future<Json>? request = knowledge ? null : book.services.fetch(entry);
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) {
        void run() {
          if (input.trim().isEmpty) return;
          update(() {
            request = book.services.fetch(entry, term: input.trim());
          });
        }

        return AlertDialog(
          title: Text(title),
          scrollable: true,
          content: SizedBox(
            width: 560,
            child: ListenableBuilder(
              listenable: book,
              builder: (_, _) {
                if (session == null ||
                    book.agents.mesh.online[peer]?.session != session ||
                    !book.services
                        .available(entry['kind'], peer: peer)
                        .any((v) => v['id'] == id)) {
                  return const Text('服务已关闭或设备已断开');
                }
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (knowledge)
                      TextField(
                        onChanged: (v) => input = v,
                        autofocus: true,
                        onSubmitted: (_) => run(),
                        maxLength: 128,
                        decoration: InputDecoration(
                          hintText: '搜索文档正文',
                          counterText: '',
                          suffixIcon: IconButton(
                            onPressed: run,
                            icon: const Icon(Icons.search),
                          ),
                        ),
                      ),
                    const SizedBox(height: 12),
                    if (request != null)
                      FutureBuilder<Json>(
                        future: request,
                        builder: (context, snapshot) {
                          if (snapshot.connectionState !=
                              ConnectionState.done) {
                            return const LinearProgressIndicator();
                          }
                          if (snapshot.hasError || snapshot.data == null) {
                            return const Text('读取失败，请检查授权或重新连接');
                          }
                          try {
                            final data = snapshot.data!;
                            final rows = List<Json>.from(
                              data[knowledge ? 'matches' : 'blocks'],
                            );
                            if (rows.isEmpty) {
                              return Text(
                                knowledge
                                    ? (data['truncated'] == true
                                          ? '已检索部分文件，暂无匹配'
                                          : '未找到相关内容')
                                    : '没有可预览的静态内容',
                              );
                            }
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                for (final r in rows.take(80)) ...[
                                  if (knowledge)
                                    Text(
                                      r['source'],
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelLarge,
                                    ),
                                  if (!knowledge && r['image'] != null)
                                    Image.memory(
                                      base64Decode(r['image']),
                                      cacheWidth: 720,
                                      cacheHeight: 720,
                                      fit: BoxFit.contain,
                                      height: 220,
                                      errorBuilder: (_, _, _) =>
                                          const Text('图片不可用'),
                                    )
                                  else
                                    SelectableText(
                                      r[knowledge ? 'excerpt' : 'text'],
                                    ),
                                  if (knowledge && quote != null)
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: TextButton.icon(
                                        onPressed: () {
                                          Navigator.pop(ctx);
                                          quote(
                                            '【知识库摘录】$title · ${r["source"]}\n> ${r["excerpt"]}\n',
                                          );
                                        },
                                        icon: const Icon(Icons.format_quote),
                                        label: const Text('引用到输入框'),
                                      ),
                                    ),
                                  const SizedBox(height: 12),
                                ],
                                if (data['truncated'] == true)
                                  const Text('仅显示部分结果，请缩小搜索范围'),
                              ],
                            );
                          } catch (_) {
                            return const Text('无法显示此内容');
                          }
                        },
                      ),
                  ],
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );
}

class ServicePanel extends StatelessWidget {
  const ServicePanel(this.book, this.peer, {super.key});
  final Conversations book;
  final String peer;
  Future<void> add(BuildContext context) async {
    final kind = await sheet<String>(context, '向此设备共享', [
      option('model', '模型', '允许调用，使用本机额度', _icons['model']!),
      option('knowledge', '知识库', '只读检索已授权目录的 TXT、MD、CSV', _icons['knowledge']!),
      option('web', '网页预览', '选择 HTML 文件，展示正文与目录内图片', _icons['web']!),
    ]);
    if (kind == null || !context.mounted) return;
    try {
      final choices = kind == 'model'
          ? [
              for (final p in book.profiles)
                if (book.execution.readyModel(p))
                  {'id': p.id, 'name': p.label, 'description': p.service},
            ]
          : await folderRows();
      if (!context.mounted) return;
      if (choices.isEmpty) throw kind == 'model' ? '请先配置可用模型' : '请先添加授权目录';
      final resource = await sheet<String>(
        context,
        kind == 'model' ? '选择模型' : '选择授权目录',
        [
          for (final r in choices)
            option(r['id'], r['name'], r['description'] ?? '', _icons[kind]!),
        ],
      );
      if (!context.mounted || resource == null) return;
      final String name = choices.singleWhere(
        (r) => r['id'] == resource,
      )['name'];
      String? page;
      if (kind == 'web') {
        final pages = (await folderRows({'root': resource, 'path': <String>[]}))
            .where(
              (r) =>
                  r['dir'] == false &&
                  visibleName(r['name']) &&
                  RegExp(r'\.html?$', caseSensitive: false).hasMatch(r['name']),
            )
            .toList();
        if (!context.mounted) return;
        if (pages.isEmpty) throw '目录顶层没有 HTML 文件';
        page = await sheet<String>(context, '选择预览页面', [
          for (final v in pages) option(v['name'], v['name'], name, Icons.web),
        ]);
        if (!context.mounted || page == null) return;
      }
      String label = page ?? name;
      final title = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('共享给 ${book.execution.name(peer)}'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: label,
                onChanged: (v) => label = v,
                maxLength: 100,
                decoration: const InputDecoration(labelText: '服务名称'),
              ),
              Text(switch (kind) {
                'model' => '对方可以使用此模型的额度。共享服务不会复制密钥。',
                'knowledge' => '对方可搜索「$name」及子目录，查看匹配片段和相对文件名。',
                _ => '对方可查看 $page 的静态正文与引用的本目录图片。',
              }),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, label.trim()),
              child: const Text('共享'),
            ),
          ],
        ),
      );
      if (!context.mounted || title == null) return;
      if (!book.agents.mesh.online.containsKey(peer)) throw '设备已离线';
      book.services.publish(peer, kind, resource, title, page: page);
    } catch (e) {
      if (context.mounted) {
        showAppNotice(context, e is String ? e : '请检查目录授权或模型设置');
      }
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: book,
    builder: (_, _) {
      final svc = book.services;
      final mine = svc.forPeer(peer).toList();
      final theirs = [
        for (final k in _kinds.keys) ...svc.available(k, peer: peer),
      ];
      return ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: const Text('共享服务'),
        subtitle: Text('我共享的 ${mine.length} · 对方提供的 ${theirs.length}'),
        children: [
          for (final v in theirs)
            ListTile(
              leading: Icon(_icons[v['kind']]),
              title: Text(v['label']),
              subtitle: Text('对方提供 · ${_kinds[v["kind"]]}'),
              onTap: () async {
                if (v['kind'] != 'model') {
                  await readService(context, book, v);
                  return;
                }
                try {
                  svc.useModel(v);
                  showAppNotice(context, '当前对话已选择 ${v["label"]}');
                } catch (e) {
                  showAppNotice(context, e.toString());
                }
              },
            ),
          for (final v in mine)
            ListTile(
              leading: Icon(_icons[v['kind']]),
              title: Text(v['label']),
              subtitle: Text(
                '我共享的 · ${_kinds[v["kind"]]}${svc.lookup(peer, v["id"]) == null ? " · 已暂停" : ""}',
              ),
              trailing: TextButton(
                onPressed: () => svc.revoke(v['id']),
                child: const Text('停止共享'),
              ),
            ),
          ListTile(
            leading: const Icon(Icons.add),
            title: const Text('添加共享服务'),
            onTap: book.agents.mesh.online.containsKey(peer)
                ? () => add(context)
                : null,
          ),
        ],
      );
    },
  );
}
