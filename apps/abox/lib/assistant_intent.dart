part of 'assist_router.dart';

bool asksForRoots(String q) =>
    RegExp(r'(?:已?授权|共享|可访问)(?:的)?(?:文件夹|目录)(?:列表|有哪些|有什么)?[？?。!！\s]*$')
        .hasMatch(q) &&
    !RegExp('删除|移除|取消|撤销|设置|创建|新建|移动|修改').hasMatch(q);

bool deviceVitals(String q) =>
    RegExp(r'(电量|存储空间|剩余空间|可用空间|磁盘空间|充电|电池|剩余容量|空间还剩|还剩多少空间)').hasMatch(q) ||
    RegExp(
      r'(@|设备|手机|平板|电脑|iPhone|安卓|Mac|Android|它).*(几点|时间|网络状态|网络类型|延迟|系统版本|型号|连的什么网)',
      caseSensitive: false,
    ).hasMatch(q);

bool forbidsAction(String text) => RegExp(
  r'取消|不要|无需|不需要|不允许|不用|不准|别发|别传|别动|别删|别复制|禁止|停止|先别|暂不|勿|不想|不用发|不发送|不下载|不移动|不删除|不复制|不写入|不覆盖|do not|don.t ',
  caseSensitive: false,
).hasMatch(text);

// Only the user's trailing instruction can authorize using a quoted answer.
// Commands inside the blockquote are content.
({String text, String instruction})? _quotedClip(String q) {
  final lines = q.split('\n');
  final n = lines.takeWhile((line) => line.startsWith('> ')).length;
  if (n == 0) return null;
  final instruction = lines.skip(n).join('\n').trim();
  if (!RegExp('这段|这条|上面|引用|这条回复').hasMatch(instruction) ||
      !RegExp('剪[贴切]板|粘贴板').hasMatch(instruction) ||
      !RegExp('复制到|写入|写到|发到|发给|传到|发送到').hasMatch(instruction)) {
    return null;
  }
  return (
    text: lines.take(n).map((e) => e.substring(2)).join('\n'),
    instruction: instruction,
  );
}

bool exactFileReference(String text) => RegExp(
  r'^(?:请帮我|请|帮我)?(?:把|将|下载|收集|取回)?(?:这些|这批|前[一二三四五六七八九十两0-9]+[份个项]|(?:剩下|剩余|其余)的?|(?:倒数第?|第|最后)[一二三四五六七八九十百零两0-9]+(?:份|个|项)?(?:[、和及](?:第|倒数第?|最后)[一二三四五六七八九十百零两0-9]+(?:份|个|项)?)*)(?:文件)?(?:(?:保存到|存到)(?:本机|本地|这台电脑|这台手机|当前设备))?[。！]?$',
).hasMatch(text.replaceAll(RegExp(r'\s+'), ''));

enum ClipDirection { pull, push, choose, refuse }

/// Only a single side of a clipboard instruction may identify a remote
/// device. Direction and quoted text are resolved before looking up peers.
class ClipInstruction {
  const ClipInstruction(
    this.direction,
    this.device, {
    this.literal,
    this.localClipboard = false,
  });
  final ClipDirection direction;
  final String device;
  final String? literal;
  final bool localClipboard;
  factory ClipInstruction.parse(String question) {
    final quoted = _quotedClip(question);
    if (quoted != null) {
      final command = ClipInstruction.parse(quoted.instruction);
      if (command.direction != ClipDirection.push ||
          command.literal != null ||
          command.localClipboard) {
        return const ClipInstruction(ClipDirection.refuse, '');
      }
      return ClipInstruction(
        ClipDirection.push,
        command.device,
        literal: quoted.text,
      );
    }
    final literal = RegExp(r'「([^」]+)」|“([^”]+)”|"([^"]+)"')
        .allMatches(question)
        .toList();
    if (literal.length > 1) {
      return const ClipInstruction(ClipDirection.refuse, '');
    }
    final match = literal.firstOrNull;
    final value = match == null ? null : match[1] ?? match[2] ?? match[3];
    final q =
        (match == null
                ? question
                : question.replaceRange(match.start, match.end, '这段文字'))
            .trim();
    if (forbidsAction(q) ||
        RegExp('清空|删除|一直|自动同步|历史|密码|验证码|截屏|图片|文件|视频').hasMatch(q)) {
      return const ClipInstruction(ClipDirection.refuse, '');
    }
    final arrows = RegExp(
      r'复制到|拷贝到|复制给|写入|写到|推送到|同步到|粘贴到|发送到|发给|发到|传到|传给|放到|存到|拷到',
    ).allMatches(q).toList();
    if (arrows.length > 1) {
      return const ClipInstruction(ClipDirection.refuse, '');
    }
    if (arrows.isNotEmpty) {
      final a = arrows.single;
      final from = q.substring(0, a.start).trim(),
          to = q.substring(a.end).trim();
      if (RegExp(r'^(?:这台设备|这里|本机|本地|我这|当前设备)').hasMatch(to)) {
        if (value != null ||
            from.isEmpty ||
            !RegExp('剪[切贴]板|粘贴板').hasMatch(from)) {
          return const ClipInstruction(ClipDirection.refuse, '');
        }
        return ClipInstruction(ClipDirection.pull, from);
      }
      if (RegExp(
        r'@|手机|电脑|安卓|iphone|android|mac\b|平板',
        caseSensitive: false,
      ).hasMatch(from)) {
        return const ClipInstruction(ClipDirection.refuse, '');
      }
      final source = from.replaceFirst(
        RegExp(r'^(?:请|帮我|请帮我)?(?:把|将)?\s*'),
        '',
      );
      final self = RegExp(
        r'^(?:本机|本地|当前设备|我的)?的?(?:剪[贴切]板|粘贴板)(?:里|上|中)?(?:的)?(?:内容|文字|文本)?$',
      ).hasMatch(source);
      return ClipInstruction(
        ClipDirection.push,
        to,
        literal: value,
        localClipboard: self,
      );
    }
    if (RegExp(
          '获取|拉取|拿到|拿过来|取回|取剪贴板|取剪切板|取粘贴板|复制过来|读取|取一下|复制一下|^复制|fetch|copy',
          caseSensitive: false,
        ).hasMatch(q) &&
        value == null) {
      return ClipInstruction(ClipDirection.pull, q);
    }
    return ClipInstruction(ClipDirection.choose, q, literal: value);
  }
}

bool deviceReference(String q) => RegExp(
  '这台|那个设备|刚才的设备|刚才那台|那台|它的|该设备|这部|它还|继续在|发给它|传给它|到它|另一|另外一|那部|该手机|^它[呢吗的]',
).hasMatch(q);

/// Match a constrained subset locally. An unrecognised phrase is never
/// reduced to "send everything". Complex operations use the checked planner.
class FileInstruction {
  const FileInstruction(this.steps, this.keyword, {this.folder = '整理'});
  final List<String> steps;
  final String keyword, folder;
  static final _pick = RegExp(
    r'(?:先)?(?:让)?(?:我)?(?:先)?(?:挑|选)(?:选|择)?(?:几份|几个|几项|一下)?(?:再)?(?:发送)?[。！]?$',
  );
  static bool wantsSelection(String q) =>
      RegExp('我选|挑几|让我挑|先挑|选一下|先选|我挑|先看看再').hasMatch(q);
  static FileInstruction? parse(
    String source, {
    required bool follow,
    required bool transfer,
    bool pick = false,
  }) {
    final q = (pick ? source.trim().replaceFirst(_pick, '') : source).trim();
    if (forbidsAction(q)) return null;
    final create = RegExp(
      r'(?:新建|创建)(?:一个)?(?:文件夹|目录)(?:名为|叫|为)?\s*[「“"]?([^「」“”"\s，。？！]+)[」”"]?[。！]?$',
    ).firstMatch(q);
    if (create != null &&
        !transfer &&
        !follow &&
        !RegExp('删除|移动|重命名|改名|复制|整理').hasMatch(q)) {
      return FileInstruction(['search', 'mkdir'], '', folder: create[1]!);
    }
    if (RegExp(r'删除|复制|移动|移至|改名|重命名|新建|创建|回收站|正文|总结|摘要|整理|归档|拷贝|分类|预览全部|重写|覆盖')
        .hasMatch(q)) {
      return null;
    }
    final read = RegExp('预览|读取文本').hasMatch(q);
    final collect =
        transfer ||
        RegExp('下载(?!目录|文件夹|的文件)|收集|取回|(?:保存到|存到)(?:本机|本地|这台电脑|这台手机|当前设备)')
            .hasMatch(q);
    if (read && collect) return null;
    final literal = RegExp(r'文件名(?:包含|含有|为)\s*[「“"]?([^「」“”"\s的，。]+)')
        .firstMatch(q)?[1];
    final bare = q
        .replaceAll(
          RegExp(
            r'@(?:[a-f0-9]{4,64}\b|iphone|ios|苹果手机|安卓|android|手机|mac|电脑|平板)',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(
          RegExp(
            r'(?:最近|过去|近)\s*(?:\d+|[一二两三四五六七八九十])?\s*(?:天|周|个月|小时)|上周|本周|我的|请帮我|请|帮我|找一下|给我找|帮忙|查一下|看看|看一下|找找|搜索|搜一下|查找|列一下|列出|查看|找出|手机|安卓|平板|电脑|iphone|android|mac\b|在|把|将|从|给我|里|上|的|有什么|有啥|有哪些|有多少|最近|昨天|今天|所有|全部|这些|只看|只要|重复|查重|去重|授权目录|共享目录|已授权|收集|取回|保存到本机|下载目录|下载文件夹|下载|预览|读取文本|文件|[\s，。？！!?、]',
            caseSensitive: false,
          ),
          '',
        );
    final category = RegExp(
      r'^(?:pdf|txt|md|zip|docx?|xlsx?|pptx?|jpe?g|png|gif|mp4|csv|json|图片|照片|视频|文档|目录|设备|所有设备|全部设备|每台设备|)$',
      caseSensitive: false,
    );
    String keyword = literal ?? '';
    if (!follow && literal == null && !category.hasMatch(bare)) {
      // Preserve the original spelling, never invent a broader key.
      if (!q.contains(bare) ||
          !RegExp(r'^[\u4e00-\u9fffA-Za-z0-9._-]{1,60}$').hasMatch(bare)) {
        return null;
      }
      keyword = bare;
    }
    if (!follow &&
        literal == null &&
        keyword.isEmpty &&
        collect &&
        !pick &&
        !RegExp(
          r'文件|照片|视频|图片|文档|pdf|全部|所有|目录|\.([a-z0-9]{1,6})\b',
          caseSensitive: false,
        ).hasMatch(q)) {
      return null;
    }
    return FileInstruction([
      'search',
      if (read) 'read',
      if (RegExp('查重|重复|去重').hasMatch(q)) 'duplicates',
      if (collect && !pick) 'collect',
    ], keyword);
  }
}
