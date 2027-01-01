part of 'directories.dart';

// The model can describe a pipeline. Device identity, paths, credentials,
// execution ownership and grants never come from its output.
class Pipeline {
  const Pipeline({
    this.ext = '',
    this.minBytes = 0,
    this.limit = 1000,
    this.unique = false,
    this.direct = false,
    this.review = false,
    this.ai = false,
    this.large = false,
    this.rules = const [],
    this.any = false,
    this.day = 1,
    this.wifi = false,
    this.powered = false,
    this.savePower = false,
    this.photos = false,
    this.scope,
    this.baseline = const {},
    this.newPaths = false,
    this.allowNewPaths = false,
  });
  // Relative paths are kept on the source. A repeat draft carries only
  // path fingerprints and versions, never an access grant.
  final String? scope;
  final Map<String, String> baseline;
  final bool newPaths, allowNewPaths;
  bool _inScope(Entry row) {
    if (scope == null) return true;
    final version = baseline[_hash(row['path'])];
    return newPaths
        ? version == null
        : version != null && version != row['hash'];
  }

  final String ext;
  final bool large, any, wifi, powered, savePower, photos;
  final int day;
  bool get conditional => wifi || powered || savePower;
  String? blocked(Entry? state) {
    if (wifi && state?['wifi'] != true) return '等待 Wi-Fi';
    if (powered && state?['powered'] != true) return '等待接通电源';
    if (savePower && state?['low'] != false) return '等待电量恢复';
    return null;
  }

  final List<FileRule> rules;
  int get capacity => large ? 10000 : limit;
  final int minBytes, limit;
  final bool unique, direct, review, ai;
  Entry get wire => {
    if (scope != null) ...{
      'scope': scope,
      'baseline': baseline,
      'newPaths': newPaths,
      'allowNewPaths': allowNewPaths,
    },
    if (day != 1) 'day': day,
    if (wifi) 'wifi': true,
    if (powered) 'powered': true,
    if (savePower) 'savePower': true,
    if (photos) 'photos': true,
    'ext': ext,
    'minBytes': minBytes,
    'limit': limit,
    'unique': unique,
    'direct': direct,
    'review': review,
    'ai': ai,
    if (large) 'large': true,
    if (any) 'any': true,
    if (rules.isNotEmpty) 'rules': rules.map((r) => r.wire).toList(),
  };
  factory Pipeline.read(Entry v) {
    final p = Pipeline(
      scope: v['scope'],
      baseline: Map<String, String>.from(v['baseline'] ?? {}),
      newPaths: v['newPaths'] ?? false,
      allowNewPaths: v['allowNewPaths'] ?? false,
      day: v['day'] ?? 1,
      wifi: v['wifi'] ?? false,
      powered: v['powered'] ?? false,
      savePower: v['savePower'] ?? false,
      photos: v['photos'] ?? false,
      ext: v['ext'] ?? '',
      minBytes: v['minBytes'] ?? 0,
      limit: v['limit'] ?? 1000,
      unique: v['unique'] ?? false,
      direct: v['direct'] ?? false,
      review: v['review'] ?? false,
      ai: v['ai'] ?? false,
      large: v['large'] ?? false,
      any: v['any'] ?? false,
      rules: [for (final r in v['rules'] ?? []) FileRule.read(r)],
    );
    if (p.newPaths && !p.allowNewPaths ||
        p.scope == null &&
            (p.newPaths || p.baseline.isNotEmpty || p.allowNewPaths) ||
        p.scope != null &&
            (!_taskId.hasMatch(p.scope!) ||
                p.baseline.isEmpty ||
                p.baseline.length > 512 ||
                !p.baseline.entries.every(
                  (e) => _digest(e.key) && _digest(e.value),
                ))) {
      throw '原清单范围无效，请重新创建自动化';
    }
    if (!RegExp(r'^[a-z0-9]{0,12}$').hasMatch(p.ext) ||
        p.day < 1 ||
        p.day > 31 ||
        p.minBytes < 0 ||
        p.minBytes > 16 << 30 ||
        p.rules.length > 20 ||
        (p.large && p.limit != 1000) ||
        p.limit < 1 ||
        p.limit > 1000) {
      throw '筛选范围无效';
    }
    return p;
  }
  bool matches(Entry row) =>
      _inScope(row) &&
      (rules.isEmpty ||
          (any
              ? rules.any((r) => r.matches(row))
              : rules.every((r) => r.matches(row)))) &&
      (!photos ||
          RegExp(
            r'\.(jpe?g|png|webp|heic|heif|avif|gif|dng)$',
            caseSensitive: false,
          ).hasMatch(row['path'])) &&
      row['size'] >= minBytes &&
      (ext.isEmpty || (row['path'] as String).toLowerCase().endsWith('.$ext'));
  List<String> stages(FlowSpec f) => [
    if (scope != null)
      newPaths ? '仅新增的匹配文件' : '仅原清单中 ${baseline.length} 份文件的新版本',
    if (wifi) '执行端 Wi-Fi',
    if (powered) '执行端接通电源',
    if (savePower) '避开低电量',
    if (photos) '仅照片格式',
    if (direct) '等待直连',
    '搜索${f.keyword.isEmpty ? "全部文件" : "名称含「${f.keyword}」"}',
    if (ext.isNotEmpty) '只保留 .$ext',
    if (minBytes > 0) '至少 $minBytes 字节',
    if (rules.isNotEmpty) any ? '命中任一条件' : '依次满足全部条件',
    for (final r in rules) r.title,
    if (large) '分段整理 · 至多 10000 项',
    if (f.action != 'duplicates') '跳过已处理的版本',
    if (unique) '内容去重',
    if (limit < 1000) '每次至多 $limit 项',
    if (review) '逐批复核',
    if (f.action == 'organize' || f.action == 'collect') ...[
      '增量备份',
      '核对 SHA-256',
      if (f.action == 'organize') '按类型归档',
    ] else if (f.action != 'search')
      flowActions[f.action]!,
    '生成执行报告',
    '通知消息中心',
  ];
  static String prompt(String q) =>
      '''你是文件工作流规划器。仅返回一个 JSON 对象，不要 Markdown，不执行任务。
字段 action 仅可为 search(清单),duplicates(查重报告),summary(摘录),sort(在来源移动整理),collect(备份下载),organize(备份并分类)。
“按类型整理原件”、“移动”、“整理来源”必须用 sort。只有明确同时要求备份或下载并分类时才用 organize。未要求备份、收集、下载的指令绝不能选择 collect 或 organize。
keyword 是原话中的文件名关键词，未指定填空字符串。ext 是小写扩展名，不含点，未指定为空字符串。minBytes 是最小字节数，默认0。limit 是每批最多项数，默认1000。unique 表示跳过重复内容，direct 表示仅直连，review 表示每批复核，三个字段为布尔值，默认false。trigger 仅可为 daily,hour,change,connect,manual。minute 为每天从零点起的分钟数，未指定540。
示例 {"action":"collect","keyword":"报告","ext":"","minBytes":0,"limit":1000,"unique":true,"direct":false,"review":false,"trigger":"daily","minute":600}
不得自行增加权限。${FlowSpec.parse(q).action == 'sort' ? '本请求只允许在来源整理原件，action 必须是 sort。' : ''}用户描述如下
$q''';
  static FlowSpec proposal(String q, Entry args) {
    final base = FlowSpec.parse(q);
    if (args.keys.any(
      (k) => !const {
        'action',
        'keyword',
        'ext',
        'minBytes',
        'limit',
        'unique',
        'direct',
        'review',
        'trigger',
        'minute',
      }.contains(k),
    )) {
      throw '模型返回了不受支持的步骤';
    }
    final String action = args['action'], keyword = args['keyword'];
    final extra = Pipeline.read({
      ...args,
      'day': base.pipeline.day,
      if (base.pipeline.rules.isNotEmpty) 'rules': base.pipeline.wire['rules'],
      'photos': base.pipeline.photos,
      if (base.pipeline.ext.isNotEmpty) 'ext': base.pipeline.ext,
      if (base.pipeline.unique) 'unique': true,
      'powered': base.pipeline.powered,
      'savePower': base.pipeline.savePower,
      'wifi': base.pipeline.wifi,
      // Inspection needs both copies to report a duplicate.
      if (action == 'duplicates') 'unique': false,
      'ai': true,
      if (base.pipeline.large && action == 'sort') ...{
        'large': true,
        'limit': 1000,
      },
    });
    if (!q.toLowerCase().contains(keyword.toLowerCase()) ||
        (base.keyword.isNotEmpty && keyword != base.keyword) ||
        (action == 'sort' &&
            (base.action != 'sort' || RegExp('不动|只查|不要|禁止|别动').hasMatch(q))) ||
        (['collect', 'organize'].contains(action) &&
            !RegExp('备份|收集|下载|取回|保存到').hasMatch(q)) ||
        (action == 'summary' && !RegExp('摘要|总结|要点|摘录').hasMatch(q)) ||
        (RegExp('仅直连|只在直连').hasMatch(q) && !extra.direct) ||
        (RegExp('每批复核|每次确认').hasMatch(q) && !extra.review)) {
      throw '模型计划与指令范围不一致，请调整描述';
    }
    final validated = FlowSpec.read({
      'action': action,
      'keyword': keyword,
      'trigger': args['trigger'],
      'minute': args['minute'],
      'days': base.days,
      'pipeline': extra.wire,
    });
    // An explicit schedule takes precedence over the model's guess.
    final schedule = RegExp('每周|每星期|每月|每天|每日|每晚|每早|每小时|设备连接时|目录有?变化时|仅手动|设备上线')
        .hasMatch(q);
    final clock = RegExp(r'\d{1,2}[:：点时]|[零一二两三四五六七八九十]点').hasMatch(q);
    // A plain backup must never introduce a classification step.
    final backup =
        ['collect', 'organize'].contains(action) &&
        ['collect', 'organize'].contains(base.action);
    return FlowSpec(
      backup ? base.action : action,
      keyword,
      schedule ? base.trigger : validated.trigger,
      base.timed && clock ? base.minute : validated.minute,
      validated.days,
      extra,
    );
  }
}

extension SmartFlow on Automation {
  Future<FlowSpec> planWithModel(String q) async {
    if (q.trim().isEmpty || q.length > 600 || sensitiveText(q)) {
      throw '请使用 600 字内的非敏感描述';
    }
    FlowSpec.parse(q);
    final book = engine.book;
    final p = book.selected;
    if (p == null || book.active != null) throw '请选择空闲的模型服务';
    final planner = FilePlanRun(book, []);
    final answer = await planner.modelPlan(
      p,
      book.current.modelRoute,
      task: Pipeline.prompt(q),
      proposal: true,
    );
    if (engine.closed) throw '连接已关闭';
    return Pipeline.proposal(q, answer);
  }

  Future<List<Entry>> previewScope(String peer, FlowSpec spec) async {
    final r = await engine.chatRpc(peer, {
      'op': 'previewFlow',
      'id': _nonce(),
      'spec': spec.wire,
    });
    return List<Entry>.from(r['sample']);
  }
}
