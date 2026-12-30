final _sensitivePattern = RegExp(
  r'(^\s*\d{4,8}\s*$|验证码|一次性密码|密码[:：]|-----BEGIN [^\n]*PRIVATE KEY|bearer\s+\S+|(?:api[_-]?key|password|secret|token)\s*[:=]|(?:sk-|ghp_|AKIA)[A-Za-z0-9_-]{12,})',
  caseSensitive: false,
);

bool sensitiveText(String text) => _sensitivePattern.hasMatch(text);
