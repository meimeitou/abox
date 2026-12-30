part of 'workspace.dart';

extension _AssistantClipboard on _WorkspaceState {
  Future<String?> askInline(
    Turn turn,
    Widget Function(ValueChanged<String?> finish) content,
  ) async {
    final q = _TargetQuestion(turn, const [], false, false);
    q.panel = (_) => content(q.finish);
    pendingTarget = q;
    book.save();
    try {
      return await q.answer.future;
    } finally {
      if (pendingTarget == q) pendingTarget = null;
    }
  }

  Future<void> handleClipboard(String text) async {
    final topic = current;
    final command = ClipInstruction.parse(text);
    final clips = widget.clips;
    // Never persist a quoted payload, and never hand it to the model.
    var cancelled = false, fetching = false;
    final turn = book.beginTask(
      command.literal == null && !text.contains('> ') && !sensitiveText(text)
          ? text
          : '复制指定文字到设备剪贴板',
      () {
        cancelled = true;
        pendingTarget?.finish(null);
        if (fetching) clips?.cancel();
      },
    )..result = {'clipboard': true};
    bool active() =>
        mounted &&
        book.active == topic &&
        current == topic &&
        !cancelled &&
        topic.autoTools &&
        (topic.route == null ||
            topic.route?['peer'] == null && topic.route?['tools'] == true);
    void check() {
      if (!active()) throw '操作已取消或当前智能体未开启设备工具';
    }

    try {
      check();
      if (command.direction == ClipDirection.refuse) {
        throw '没有操作剪贴板。请指定一次读取或写入的设备与内容。';
      }
      final choice = choosePeers(
        command.device,
        book.info.ranked(widget.peers.where((p) => p.trusted)),
        selected: contextPeer(command.device),
        preferred: book.replica.preferred,
        lastPlatforms: lastPlatforms,
      );
      if (choice.options.isEmpty) throw '没有匹配的已配对设备';
      final id = choice.options.length == 1
          ? choice.options.single.id
          : await clarify(
              turn,
              choice.options,
              destination: command.direction == ClipDirection.push,
            );
      check();
      if (id == null) throw '已取消';
      final peer = widget.peers
          .where((p) => p.id == id && p.trusted)
          .firstOrNull;
      if (peer == null || !peer.connected || peer.session.isEmpty) {
        throw '目标设备离线，请上线后重新发起';
      }
      if (clips == null) throw '请先开启设备连接';
      if (!book.tools.permitsAgent(AgentTool.clipboard.permission, id) ||
          peer.clipboard == 'block') {
        throw '剪贴板权限已关闭';
      }
      final name = peer.cardName;
      var direction = command.direction;
      if (direction == ClipDirection.choose) {
        final answer = await askInline(
          turn,
          (finish) => Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Text('要往哪个方向复制？'),
              OutlinedButton(
                onPressed: () => finish('pull'),
                child: Text('从 $name 复制到本机'),
              ),
              OutlinedButton(
                onPressed: () => finish('push'),
                child: Text('从本机复制到 $name'),
              ),
              TextButton(
                onPressed: () => finish(null),
                child: const Text('取消'),
              ),
            ],
          ),
        );
        check();
        if (answer == null) throw '已取消';
        direction = answer == 'pull' ? ClipDirection.pull : ClipDirection.push;
      }
      turn.result!['sourcePeers'] = [peer.id];
      if (direction == ClipDirection.pull) {
        turn.answer = '从 $name 获取剪贴板…';
        book.save();
        fetching = true;
        final error = await clips.fetchReceipt(peer);
        fetching = false;
        check();
        if (error.isNotEmpty) throw error;
        turn.answer = '已从 $name 复制到本机，可以直接粘贴。';
      } else {
        var value = command.literal;
        if (value == null &&
            (command.localClipboard ||
                command.direction == ClipDirection.choose)) {
          value = await clips.readForTransfer();
          check();
        }
        final input = TextEditingController(text: value);
        try {
          if (value == null) {
            var submitted = false;
            final content = await askInline(
              turn,
              (finish) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('要复制到 $name 的是哪段文字？'),
                  TextField(
                    controller: input,
                    maxLines: 3,
                    decoration: const InputDecoration(hintText: '输入要发送的文字'),
                  ),
                  Wrap(
                    children: [
                      TextButton(
                        onPressed: () => finish(null),
                        child: const Text('取消'),
                      ),
                      TextButton(
                        onPressed: () {
                          if (!submitted && input.text.trim().isNotEmpty) {
                            submitted = true;
                            finish(input.text);
                          }
                        },
                        child: const Text('核对内容'),
                      ),
                    ],
                  ),
                ],
              ),
            );
            check();
            if (content == null) throw '已取消';
            value = content;
          }
          final payload = value;
          turn.answer = '正在核对 $name 的剪贴板状态…';
          book.save();
          await clips.writeOnce(
            peer,
            payload,
            active: active,
            confirm: () async {
              final decision = await askInline(
                turn,
                (finish) => Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '本机  →  $name',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          payload,
                          maxLines: 6,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 8),
                        const Text('仅复制这一次，将替换对方当前剪贴板。'),
                        Wrap(
                          spacing: 8,
                          children: [
                            TextButton(
                              onPressed: () => finish(null),
                              child: const Text('取消'),
                            ),
                            FilledButton(
                              onPressed: () => finish('ok'),
                              child: Text('复制到 ${peer.name}'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              );
              if (decision == 'ok') {
                turn.answer = '等待 $name 确认写入…';
                book.save();
              }
              return decision == 'ok';
            },
          );
          turn.answer = '已写入 $name 的剪贴板。';
        } finally {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            input.dispose();
          });
        }
      }
      turn
        ..tool = 'complete'
        ..status = 'complete';
    } catch (e) {
      turn
        ..status = cancelled ? 'cancelled' : 'error'
        ..tool = cancelled ? 'cancelled' : 'error'
        ..answer = cancelled
            ? '已取消'
            : e is String
            ? e
            : '未收到剪贴板回执，请核对设备状态。';
    } finally {
      book.finishTask();
    }
  }
}
