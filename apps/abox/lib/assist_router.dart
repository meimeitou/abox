import 'lan.dart';

part 'assistant_intent.dart';

enum AskKind { chat, devices, clipboard, files, clarify }

// A selected device scopes a detail question, but not a request for the
// connected-device list. Keep file names and questions about using the UI out.
final _deviceList = RegExp(
  r'(?:哪些设备|哪几台设备|设备列表|几台设备|多少台?设备|list devices|'
  r'(?:在线|(?:已(?:经)?|当前|正在)?连(?:接|上)(?:着|上|中)?|已配对)的?设备)'
  r'(?:在线|已连接|有哪(?:些|几台)|有几个|列表|的?(?:信息|状态|详情))?[呢吗吧？?！!。\s]*$',
  caseSensitive: false,
);

bool asksForDeviceList(String q) => _deviceList.hasMatch(q);

final _deviceDetails = RegExp(
  r'(?:设备的?(?:基本|详细)?(?:信息|详情|状态|型号|系统版本|连接方式|连接状态|参数)|'
  r'(?:手机|电脑|iPhone|Android|Mac)的?(?:设备)?(?:信息|详情|型号|系统版本)|'
  r'@[^\n@]{1,110}\s+的?(?:信息|详情|型号|系统版本|连接方式|连接状态|ABox\s*版本|状态)|'
  r'在线吗|是否在线|是否连接)'
  r'(?:是什么|有哪些|是多少)?[呢吗吧？?！!。\s]*$',
  caseSensitive: false,
);

bool _deviceQuery(String q) {
  if (RegExp(r'文件|目录|文档|剪[贴切]板|粘贴板|关键词|\.\w+$|不要|禁止').hasMatch(q)) {
    return false;
  }
  return asksForDeviceList(q) || _deviceDetails.hasMatch(q) || deviceVitals(q);
}

bool followsList(String q) => RegExp(
  r'剩余|剩下|前[一二三四五六七八九十两0-9]+[份个项]|前面那|刚列出|那几份|这几份|上周的|本周的|最大的?|最小的?|最新的?|最早的?|另外几个|这几个|它们|它们俩|这个文件|选中的|其余|第[零一二三四五六七八九十两百0-9]+|最后一个|倒数|这些|这批|上(?:一轮|一次|次|面)|刚才|其中|只(?:要|保留|看|显示)|^去重后|those files|these files',
  caseSensitive: false,
).hasMatch(q);
AskKind classifyAsk(String q, {bool hasList = false}) {
  bool hit(String pattern) => RegExp(pattern, caseSensitive: false).hasMatch(q);
  if (q.startsWith('> ')) {
    return _quotedClip(q) == null ? AskKind.chat : AskKind.clipboard;
  }
  if (hit(r'如何|怎么|为什么|怎样|解释|写一段|代码|教程|how to|what is|翻译')) return AskKind.chat;
  if (hit(r'文件内容|正文|全文|文档内容') && hit('包含|含有|搜索|检索|查找')) return AskKind.files;
  if (hit('总结|摘要|概括') && (hasList || hit(r'文件|文档|\.pdf|\.txt|\.md'))) {
    return AskKind.files;
  }
  if (hit('剪[贴切]板|粘贴板|clipboard') && !hit('文件名|正文包含')) {
    return AskKind.clipboard;
  }
  if (_deviceQuery(q)) {
    return AskKind.devices;
  }
  if (hasList &&
      listReference(q) &&
      RegExp(r'保存到|存到|发给|发到|发送到|下载|取回|传到').hasMatch(q)) {
    return AskKind.files;
  }
  if (hasList && FileInstruction.wantsSelection(q) ||
      asksForRoots(q) ||
      hit('新建文件夹|创建文件夹|新建目录|创建目录') ||
      hit('文件|文档|目录|报告|资料|照片|图片|视频|PDF') &&
          hit(
            r'有哪些|有什么|有啥|有多少|列一下|看看|看一下|帮我看|找一下|发给|传到|发到|发往|给我找|查看|列出|查重|归档|最近|查一下',
          ) ||
      hit(r'@|手机|电脑|安卓|iphone|android|mac\b') &&
          hit('搜索|找一下|查一下|查找|发给|发到|发送到|传给|转发给|传到|列出|列一下|找找|帮我找|下载|文件夹') ||
      hasList &&
          listReference(q) &&
          (destinationPattern.hasMatch(q) || hit('下载|预览|发送|只看|只要'))) {
    return AskKind.files;
  }
  if (hit(
            r'发给|发到|发送到|传给|传到|发送给|转发到|搜索|搜一下|查找|找出|帮我找|找一下|帮我搜|找找|列出|下载|收集|整理|预览|重复|去重|移动|改名|删除|复制|读取|重命名|search|find|download|list',
          ) &&
          hit(
            r'文件|目录|设备|手机|电脑|安卓|mac\b|iphone|android|\.([a-z0-9]{1,6})\b|文档|照片|图片|壁纸|pdf|files?|downloads? folder',
          ) ||
      (followsList(q) ||
              hasList &&
                  RegExp(r'^(?:大于|小于|超过|至少|最近|过去|只留|小于|不超过)').hasMatch(q)) &&
          (hit(r'文件|下载|去重|预览|删除|整理|发给|发到|传给|发送|移动|改名|复制') ||
              hasList &&
                  hit(
                    r'上周的|本周的|只要|只看|只留|只保留|显示|大于|小于|超过|至少|最近|过去|最后一个|第[一二三四五六七八九十0-9]',
                  ))) {
    return AskKind.files;
  }
  if (q.contains('@') &&
      hit('设备|空间|存储|文件|电量|目录|操作|发给|复制|内容|照片|传输|发到|发送|打开|传给|下载')) {
    return AskKind.clarify;
  }
  return AskKind.chat;
}

typedef FileMatch = Map<String, dynamic>;

class DeviceChoice {
  const DeviceChoice(this.options, {this.named = false, this.all = false});
  final List<Peer> options;
  final bool named, all;
  bool get ask => !all && options.length > 1;
}

DeviceChoice choosePeers(
  String text,
  List<Peer> ranked, {
  Map<String, String> lastPlatforms = const {},
  String preferred = '',
  String selected = '',
}) {
  final peers = ranked.where((p) => p.trusted).toList();
  final q = text
      .toLowerCase()
      .split(RegExp(r'文件名(?:包含|含有|为)|关键词|正文|文件内容|文档内容|全文'))
      .first;
  final names = <String, List<Peer>>{};
  for (final p in peers) {
    for (final s in {
      p.label,
      ...?p.alias?.split(RegExp('[、，,]')).map((v) => v.trim()),
      p.info?.model ?? '',
      p.modelName,
    }) {
      if (s.trim().isNotEmpty && q.contains(s.toLowerCase())) {
        (names[s.toLowerCase()] ??= []).add(p);
      }
    }
  }
  // Explicit IDs win over inferred platform and preferences. A missing ID
  // must never silently redirect a request to a different trusted peer.
  final ids = RegExp(r'(?:@|·\s*|\bid\s*[:：]?\s*)([a-f0-9]{4,64})(?![a-z0-9])')
      .allMatches(q)
      .map((m) => m[1]!)
      .toSet();
  if (ids.isNotEmpty) {
    final matches = <Peer>{};
    for (final prefix in ids) {
      final peersById = peers
          .where((p) => p.id.toLowerCase().startsWith(prefix))
          .toList();
      if (peersById.isEmpty) return const DeviceChoice([], named: true);
      matches.addAll(peersById);
    }
    return DeviceChoice(matches.toList(), named: true);
  }
  if (names.isNotEmpty) {
    final longest = names.keys.reduce((a, b) => a.length >= b.length ? a : b);
    final matches = names.entries
        .where((e) => !longest.contains(e.key) || e.key == longest)
        .expand((e) => e.value)
        .toSet();
    return DeviceChoice(matches.toList(), named: true);
  }
  if (q.contains('@') &&
      !RegExp(r'@(iphone|ios|苹果手机|安卓|android|手机|mac|电脑|平板)(?:[的上里\s，。！?]|$)')
          .hasMatch(q)) {
    return const DeviceChoice([], named: true);
  }
  final platforms = <String>{
    if (RegExp(r'mac(?![a-z])|电脑|笔记本|桌面端').hasMatch(q)) 'macOS',
    if (RegExp('安卓|android').hasMatch(q)) 'Android',
    if (RegExp('iphone|ios|苹果手机').hasMatch(q)) 'iOS',
  };
  if (q.contains('手机') &&
      !platforms.contains('Android') &&
      !platforms.contains('iOS')) {
    platforms.addAll(['Android', 'iOS']);
  }
  final all = RegExp(r'所有设备|全部设备|两台设备|每台设备|所有手机|全部手机|all devices').hasMatch(q);
  final another = RegExp(r'另(?:外)?[一1]?(?:台|部|个)(?:手机|设备|电脑)').hasMatch(q);
  if (another) {
    return DeviceChoice(
      peers
          .where(
            (p) =>
                p.id != selected &&
                (platforms.isEmpty ||
                    platforms.contains(
                      p.info?.platform ?? lastPlatforms[p.id],
                    )),
          )
          .toList(),
      named: true,
    );
  }
  if (!all &&
      selected.isNotEmpty &&
      (platforms.isEmpty || RegExp('这台|它的|刚才|那台').hasMatch(q))) {
    final fixed = peers.where((p) => p.id == selected).firstOrNull;
    if (fixed == null) return const DeviceChoice([], named: true);
    if (platforms.isEmpty ||
        platforms.contains(fixed.info?.platform ?? lastPlatforms[fixed.id])) {
      return DeviceChoice([fixed], named: true);
    }
  }
  if (platforms.isNotEmpty) {
    if (!all &&
        preferred.isNotEmpty &&
        !q.contains('@') &&
        !RegExp('安卓|iphone|android|ios|mac|苹果').hasMatch(q)) {
      final usual = peers
          .where(
            (p) =>
                p.id == preferred &&
                platforms.contains(p.info?.platform ?? lastPlatforms[p.id]),
          )
          .firstOrNull;
      if (usual != null) return DeviceChoice([usual], named: true);
    }
    return DeviceChoice(
      peers
          .where(
            (p) => platforms.contains(p.info?.platform ?? lastPlatforms[p.id]),
          )
          .toList(),
      named: true,
      all: all,
    );
  }
  final fixed = peers.where((p) => p.id == preferred).firstOrNull;
  if (!all && fixed != null) return DeviceChoice([fixed]);
  return DeviceChoice(peers.where((p) => p.connected).toList(), all: all);
}

// Match the original source and revision, never just the name.
Object _identity(FileMatch r) => (r['peer'], r['path'], r['hash'], r['size']);
List<FileMatch> narrowMatches(
  String question,
  List<FileMatch> rows, {
  List<FileMatch>? previous,
  DateTime? now,
}) {
  // Apply filters to the original ordering, intersected with a fresh manifest.
  if (previous != null) {
    final live = {for (final r in rows) _identity(r): r};
    rows = [
      for (final r in previous)
        if (live[_identity(r)] case final current?) FileMatch.of(current),
    ];
  }
  final q = question.toLowerCase();
  final ext = RegExp(
    r'\b(pdf|txt|md|zip|docx?|xlsx?|pptx?|jpe?g|png|gif|mp4|csv|json)\b',
  ).allMatches(q).map((m) => m[1]!).toSet();
  if (RegExp('图片|照片').hasMatch(q)) {
    ext.addAll(['png', 'jpg', 'jpeg', 'gif', 'heic', 'webp']);
  }
  if (q.contains('视频')) ext.addAll(['mp4', 'mov', 'mkv', 'avi', 'webm']);
  final constraints = RegExp(
    r'(大于|小于|不超过|超过|至少|最多|>=|<=|<|>)\s*(\d+(?:\.\d+)?)\s*([kmgt]?i?b|字节)',
  ).allMatches(q);
  final period = RegExp(r'(?:最近|过去|近)\s*(\d+|[一二两三四五六七八九十])?\s*(天|周|个月|小时)')
      .firstMatch(q);
  final today = now ?? DateTime.now();
  final day = q.contains('昨天')
      ? -1
      : q.contains('今天')
      ? 0
      : null;
  return rows.where((r) {
    final path = (r['path'] as String).toLowerCase();
    if (ext.isNotEmpty && !ext.any((v) => path.endsWith('.$v'))) return false;
    for (final m in constraints) {
      final unit = m[3]![0];
      final bytes =
          double.parse(m[2]!) *
          ({'k': 1 << 10, 'm': 1 << 20, 'g': 1 << 30, 't': 1 << 40}[unit] ?? 1);
      final int n = r['size'];
      if (!(switch (m[1]) {
        '>' || '大于' || '超过' => n > bytes,
        '<' || '小于' => n < bytes,
        '>=' || '至少' => n >= bytes,
        _ => n <= bytes,
      })) {
        return false;
      }
    }
    if (q.contains('上周') || q.contains('本周')) {
      if (r['modified'] is! int) return false;
      final t = DateTime.fromMillisecondsSinceEpoch(r['modified']);
      final monday = today.day - today.weekday + 1 - (q.contains('上周') ? 7 : 0);
      if (t.isBefore(DateTime(today.year, today.month, monday)) ||
          !t.isBefore(DateTime(today.year, today.month, monday + 7))) {
        return false;
      }
    }
    if (period != null) {
      if (r['modified'] is! int) return false;
      final t = DateTime.fromMillisecondsSinceEpoch(r['modified']);
      final n = readCount(period[1] ?? '1');
      final start = switch (period[2]) {
        '周' => today.subtract(Duration(days: n * 7)),
        '小时' => today.subtract(Duration(hours: n)),
        '个月' => DateTime(today.year, today.month - n, today.day),
        _ => today.subtract(Duration(days: n)),
      };
      if (t.isBefore(start) || t.isAfter(today)) return false;
    }
    if (day != null || q.contains('今年')) {
      if (r['modified'] is! int) return false;
      final t = DateTime.fromMillisecondsSinceEpoch(r['modified']);
      if (day == null) return t.year == today.year;
      return !t.isBefore(DateTime(today.year, today.month, today.day + day)) &&
          t.isBefore(DateTime(today.year, today.month, today.day + day + 1));
    }
    return true;
  }).toList();
}

int readCount(String number) {
  final digit = int.tryParse(number);
  if (digit != null) return digit;
  if (number == '两') return 2;
  if (number.contains('十')) {
    final parts = number.split('十');
    if (parts.length != 2) throw '无法识别序号';
    return (parts.first.isEmpty ? 1 : readCount(parts.first)) * 10 +
        (parts.last.isEmpty ? 0 : readCount(parts.last));
  }
  final n = '零一二三四五六七八九'.indexOf(number);
  if (n < 0) throw '无法识别序号';
  return n;
}

final destinationPattern = RegExp(r'发送给|发送到|转发给|转发到|发给|发到|传给|传到|直传至|传输到');
bool listReference(String q) =>
    followsList(q) || RegExp(r'^(?:大于|小于|超过|至少|最近|过去|只留|只看|不超过)').hasMatch(q);
List<FileMatch> referencedRows(String text, List<FileMatch> original) {
  final first = RegExp(r'前([一二三四五六七八九十两0-9]+)[份个项]').firstMatch(text);
  if (first != null) {
    if (RegExp('倒数|最后|第|最[大小新早]').hasMatch(text)) throw '请一次指定一种序号';
    final n = readCount(first[1]!);
    if (n < 1 || n > original.length) throw '数量超出清单范围';
    return original.take(n).toList();
  }
  final rank = RegExp(r'最(大|小|新|早)的?([一二三四五六七八九十两0-9]+)?').firstMatch(text);
  if (rank != null) {
    final field = ['大', '小'].contains(rank[1]) ? 'size' : 'modified';
    if (original.any((r) => r[field] is! int)) throw '缺少排序信息，请重新搜索';
    final sign = ['大', '新'].contains(rank[1]) ? -1 : 1;
    final sorted = List<FileMatch>.of(original)
      ..sort((a, b) => sign * (a[field] as int).compareTo(b[field]));
    final count = readCount(rank[2] ?? '1');
    if (count < 1 || count > sorted.length) throw '数量超出清单范围';
    return sorted.take(count).toList();
  }
  final matches = RegExp(r'(第|倒数第?|最后)([零一二三四五六七八九十两百0-9]+)').allMatches(text);
  final indexes = <int>{};
  for (final m in matches) {
    final n = readCount(m[2]!);
    if (n < 1 || n > original.length) throw '序号超出清单范围';
    indexes.add(m[1] == '第' ? n - 1 : original.length - n);
  }
  if (indexes.isEmpty) return original;
  if (RegExp(r'第[零一二三四五六七八九十两百0-9]+[个项]?[至到~-]第?[一二三四五六七八九十0-9]')
      .hasMatch(text)) {
    throw '请逐项选择文件，暂不支持序号范围';
  }
  return [for (final i in indexes) original[i]];
}

bool asksForRest(String text) => RegExp('剩下|剩余|其余').hasMatch(text);

/// Reconstruct the remaining set from completed operations in this branch.
/// The caller must still validate every row against the current source.
List<FileMatch> remainingRows(FileMatch latest, Iterable<FileMatch> jobs) {
  final byId = {for (final job in jobs) job['id']: job};
  final seen = <String>{};
  final consumed = <Object>{};
  var cursor = latest;
  while (cursor['parentList'] is String) {
    if (cursor['state'] != '已完成' || !seen.add(cursor['id'])) {
      throw '上次操作未完成，请重新搜索';
    }
    consumed.addAll(List<FileMatch>.from(cursor['rows']).map(_identity));
    final parent = byId[cursor['parentList']];
    if (parent == null || parent['state'] != '已完成') throw '原清单已失效，请重新搜索';
    cursor = parent;
  }
  if (consumed.isEmpty) throw '没有可排除的已传输文件，请先选择文件';
  final rest = List<FileMatch>.from(cursor['rows'])
      .where((r) => !consumed.contains(_identity(r)))
      .toList();
  if (rest.isEmpty) throw '清单中的文件已全部传输';
  return rest;
}
