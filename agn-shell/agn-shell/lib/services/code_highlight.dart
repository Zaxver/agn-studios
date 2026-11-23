// v1.4.34 · 审计 C4（第四十八批）：轻量语法高亮引擎。
//
// 构建叫停期约束下的零新依赖方案：不引 flutter_highlight/code_editor，
// 自研按扩展名分派的正则 tokenize——只服务「工作区代码/文本预览」，
// 返回 token 列表（类型 + 文本），着色由 UI 层完成（纯 Dart 可单测）。
//
// 支持语言：dart / js(ts) / json / python / shell / markdown / yaml / xml /
// html / css / java / kotlin / go / rust / c/cpp / sql / toml / ini。
library;

/// 一个高亮 token：[kind] 决定颜色，[text] 是原文。
class CodeToken {
  const CodeToken(this.kind, this.text);
  final String kind; // comment/string/number/keyword/builtin/type/plain
  final String text;
}

/// 按文件名后缀判断是否为可预览的文本文件。
bool isPreviewableText(String name) {
  final ext = _extOf(name);
  return ext.isNotEmpty && _textExts.contains(ext);
}

const Set<String> _textExts = <String>{
  'txt', 'md', 'dart', 'js', 'mjs', 'ts', 'json', 'py', 'sh', 'bash', 'zsh',
  'yaml', 'yml', 'xml', 'html', 'css', 'scss', 'java', 'kt', 'kts', 'go',
  'rs', 'c', 'h', 'cpp', 'hpp', 'cc', 'sql', 'toml', 'ini', 'cfg', 'conf',
  'log', 'csv', 'tsv', 'properties', 'gradle', 'kts.gradle', 'swift',
  'php', 'rb', 'pl', 'lua', 'r', 'm', 'mm', 'bat', 'ps1',
};

String _extOf(String name) {
  final i = name.lastIndexOf('.');
  if (i <= 0 || i == name.length - 1) return '';
  return name.substring(i + 1).toLowerCase();
}

/// 语言关键词表（按需扩充；空=无关键词语言）。
Set<String> _keywordsFor(String ext) => switch (ext) {
      'dart' || 'java' => const <String>{
          'abstract', 'as', 'assert', 'async', 'await', 'break', 'case',
          'catch', 'class', 'const', 'continue', 'default', 'do', 'else',
          'enum', 'extends', 'external', 'factory', 'false', 'final',
          'finally', 'for', 'if', 'implements', 'import', 'in', 'is', 'late',
          'library', 'mixin', 'new', 'null', 'on', 'operator', 'part',
          'rethrow', 'return', 'sealed', 'set', 'show', 'static', 'super',
          'switch', 'sync', 'this', 'throw', 'true', 'try', 'typedef',
          'var', 'void', 'while', 'with', 'yield',
        },
      'js' || 'mjs' || 'ts' => const <String>{
          'async', 'await', 'break', 'case', 'catch', 'class', 'const',
          'continue', 'default', 'delete', 'do', 'else', 'export', 'extends',
          'false', 'finally', 'for', 'function', 'if', 'import', 'in',
          'instanceof', 'let', 'new', 'null', 'of', 'return', 'static',
          'super', 'switch', 'this', 'throw', 'true', 'try', 'typeof', 'var',
          'void', 'while', 'yield',
        },
      'py' => const <String>{
          'and', 'as', 'assert', 'async', 'await', 'break', 'class',
          'continue', 'def', 'del', 'elif', 'else', 'except', 'False',
          'finally', 'for', 'from', 'global', 'if', 'import', 'in', 'is',
          'lambda', 'None', 'nonlocal', 'not', 'or', 'pass', 'raise',
          'return', 'True', 'try', 'while', 'with', 'yield',
        },
      'go' || 'rs' || 'c' || 'h' || 'cpp' || 'hpp' || 'cc' =>
        const <String>{
          'break', 'case', 'chan', 'const', 'continue', 'default', 'defer',
          'else', 'fallthrough', 'for', 'func', 'go', 'goto', 'if', 'impl', 'let', 'match', 'mod', 'mut', 'new', 'null', 'package',
          'pub', 'range', 'return', 'select', 'struct', 'super', 'trait',
          'true', 'false', 'type', 'unsafe', 'use', 'where', 'while',
          'auto', 'bool', 'char', 'class', 'delete', 'do', 'enum', 'extern',
          'float', 'friend', 'inline', 'int', 'long', 'namespace', 'operator',
          'private', 'protected', 'public', 'short', 'signed', 'sizeof',
          'static', 'template', 'this', 'throw', 'try', 'typedef', 'union',
          'unsigned', 'virtual', 'void', 'volatile',
        },
      'sh' || 'bash' || 'zsh' || 'bat' || 'ps1' => const <String>{
          'if', 'then', 'else', 'elif', 'fi', 'for', 'while', 'do', 'done',
          'case', 'esac', 'function', 'in', 'return', 'local', 'export',
          'readonly', 'set', 'unset', 'shift', 'source', 'echo', 'exit',
        },
      'sql' => const <String>{
          'SELECT', 'FROM', 'WHERE', 'INSERT', 'INTO', 'VALUES', 'UPDATE',
          'SET', 'DELETE', 'CREATE', 'TABLE', 'ALTER', 'DROP', 'INDEX',
          'VIEW', 'JOIN', 'LEFT', 'RIGHT', 'INNER', 'OUTER', 'ON', 'GROUP',
          'BY', 'ORDER', 'LIMIT', 'OFFSET', 'AS', 'AND', 'OR', 'NOT',
          'NULL', 'IS', 'IN', 'LIKE', 'BETWEEN', 'DISTINCT', 'COUNT', 'SUM',
          'AVG', 'MIN', 'MAX',
        },
      'kt' || 'kts' => const <String>{
          'as', 'break', 'by', 'catch', 'class', 'companion', 'const',
          'constructor', 'continue', 'crossinline', 'data', 'do', 'dynamic',
          'else', 'enum', 'external', 'false', 'final', 'finally', 'for',
          'fun', 'get', 'if', 'import', 'in', 'infix', 'init', 'inline',
          'interface', 'internal', 'is', 'lateinit', 'noinline', 'null',
          'object', 'open', 'operator', 'out', 'override', 'package',
          'private', 'protected', 'public', 'reified', 'return', 'sealed',
          'set', 'super', 'suspend', 'this', 'throw', 'true', 'try', 'type',
          'typealias', 'val', 'var', 'vararg', 'when', 'where', 'while',
        },
      'swift' => const <String>{
          'associatedtype', 'class', 'deinit', 'enum', 'extension', 'fileprivate',
          'func', 'import', 'init', 'inout', 'internal', 'let', 'open',
          'operator', 'private', 'protocol', 'public', 'rethrows', 'static',
          'struct', 'subscript', 'typealias', 'var', 'break', 'case',
          'continue', 'default', 'defer', 'do', 'else', 'fallthrough', 'for',
          'guard', 'if', 'in', 'repeat', 'return', 'switch', 'where', 'while',
          'as', 'false', 'is', 'nil', 'self', 'Self', 'super', 'throw', 'throws',
          'true', 'try',
        },
      'php' || 'rb' || 'pl' || 'lua' || 'r' || 'm' || 'mm' =>
        const <String>{
          'abstract', 'and', 'array', 'as', 'break', 'callable', 'case',
          'catch', 'class', 'clone', 'const', 'continue', 'declare', 'default',
          'do', 'echo', 'else', 'elseif', 'empty', 'enddeclare', 'endfor',
          'endforeach', 'endif', 'endswitch', 'endwhile', 'enum', 'extends',
          'final', 'finally', 'fn', 'for', 'foreach', 'function', 'global',
          'if', 'implements', 'include', 'instanceof', 'interface', 'lambda',
          'local', 'module', 'nil', 'next', 'not', 'or', 'package', 'pass',
          'print', 'private', 'protected', 'public', 'raise', 'require',
          'require_once', 'return', 'self', 'static', 'struct', 'super',
          'switch', 'then', 'this', 'throw', 'true', 'false', 'try', 'type',
          'unless', 'until', 'use', 'var', 'void', 'when', 'while', 'yield',
          'def', 'elsif', 'end', 'begin',
        },
      _ => const <String>{},
    };

/// 单行正则 tokenize（纯函数，可单测）。
/// 优先级：注释 > 字符串 > 数字 > 标识符（关键词/内置/普通）> 其他。
List<CodeToken> tokenizeLine(String line, String ext) {
  final tokens = <CodeToken>[];
  final keywords = _keywordsFor(ext);
  var buf = '';
  var i = 0;
  void flush() {
    if (buf.isEmpty) return;
    if (keywords.contains(buf)) {
      tokens.add(CodeToken('keyword', buf));
    } else if (_builtinPat.hasMatch(buf)) {
      tokens.add(CodeToken('builtin', buf));
    } else {
      tokens.add(CodeToken('plain', buf));
    }
    buf = '';
  }

  while (i < line.length) {
    final rest = line.substring(i);
    // 行注释（// 或 #，shell/yaml/python/ini 用 #；dart/js/java/c 用 //；
    // sql 用 --；lua 用 --）
    final commentPrefix = switch (ext) {
      'sh' || 'bash' || 'zsh' || 'py' || 'yaml' || 'yml' || 'ini' ||
      'cfg' || 'conf' || 'properties' || 'toml' || 'r' => '#',
      'sql' || 'lua' => '--',
      'bat' || 'ps1' => _batComment(line, i),
      _ => '//',
    };
    if (commentPrefix.isNotEmpty && rest.startsWith(commentPrefix)) {
      flush();
      tokens.add(CodeToken('comment', rest));
      return tokens;
    }
    // 字符串（单/双/三引号）
    if (rest.startsWith('"""') || rest.startsWith("'''")) {
      flush();
      final end = _findTripleEnd(line, i, rest.substring(0, 3));
      tokens.add(CodeToken('string', line.substring(i, end)));
      i = end;
      continue;
    }
    if (rest.startsWith('"') || rest.startsWith("'")) {
      flush();
      final q = rest[0];
      var j = 1;
      while (j < rest.length) {
        if (rest[j] == '\\') {
          j += 2;
        } else if (rest[j] == q) {
          j++;
          break;
        } else {
          j++;
        }
      }
      tokens.add(CodeToken('string', rest.substring(0, j)));
      i += j;
      continue;
    }
    // 数字（整数/小数/十六进制）
    final num = RegExp(r'^0x[0-9a-fA-F]+|^[0-9]+(\.[0-9]+)?').firstMatch(rest);
    if (num != null) {
      flush();
      tokens.add(CodeToken('number', num.group(0)!));
      i += num.group(0)!.length;
      continue;
    }
    // 标识符
    final idf = RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*').firstMatch(rest);
    if (idf != null) {
      flush();
      buf = idf.group(0)!;
      // 关键词优先于类型启发式（True/False/String 等大写关键词正确着色）
      if (keywords.contains(buf)) {
        tokens.add(CodeToken('keyword', buf));
      } else if (buf.isNotEmpty && buf[0].toUpperCase() == buf[0] &&
          _typePat.hasMatch(buf)) {
        tokens.add(CodeToken('type', buf));
      } else if (_builtinPat.hasMatch(buf)) {
        tokens.add(CodeToken('builtin', buf));
      } else {
        tokens.add(CodeToken('plain', buf));
      }
      buf = '';
      i += idf.group(0)!.length;
      continue;
    }
    // 其他单字符（符号/空白）
    buf += rest[0];
    i++;
  }
  flush();
  return tokens;
}

/// bat/ps1 行注释前缀判定。
String _batComment(String line, int i) {
  if (line.startsWith('::', i)) return '::';
  if (line.startsWith('REM ', i) || line.startsWith('rem ', i)) return 'REM';
  return '';
}

int _findTripleEnd(String line, int start, String q) {
  var j = start + 3;
  while (j < line.length) {
    if (line.startsWith(q, j)) return j + 3;
    j++;
  }
  return line.length;
}

final RegExp _builtinPat =
    RegExp(r'^(print|println|printf|echo|len|range|str|int|float|bool|'
        r'list|dict|set|tuple|type|isinstance|super|new|delete|typeof|'
        r'instanceof|require|module|exports|console|await|async|'
        r'String|int|double|bool|num|List|Map|Set|Object|Future|void|'
        r'print|println)!?$');

final RegExp _typePat = RegExp(r'^[A-Z][A-Za-z0-9_]*$');