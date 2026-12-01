// v5 S-4：条件表达式求值器（Operit ConditionEvaluator.kt 源码级移植）。
//
// 表达式语法（对照 operit core/tools/condition/ConditionEvaluator.kt）：
//  - 字面量：true/false/null/数字/单双引号字符串（支持 \n \r \t \\ \' \" 转义）；
//  - 标识符：字母/数字/下划线/点（如 platform.android、android.permission_level），
//    求值时从 capabilities 快照取名（缺名 → Null）；
//  - 数组字面量：[expr, expr, ...]（in 运算符右侧容器）；
//  - 一元：!expr；
//  - 二元（优先级低→高）：|| → && → == != → >= <= > < in → 一元；
//  - 括号分组 (expr)；
//  - 值体系：Bool / Num / Str / Null / Array 五型 + isTruthy 真值判定
//    （空串/0/false/null/空数组为假）+ 比较（Num/Bool 按数值、Str 按字典序、
//    Null/Array 比较抛错）。
//
// 求值语义：evaluate(expression, capabilities) → bool；空表达式恒 true；
// 任何词法/语法/求值异常 → false（宽松失败，与 Operit 同口径——条件失败
// 不应该炸掉宿主流程）。
//
// AGN 接入点：本文件是纯逻辑层（零依赖），由宿主构建 capabilities 快照：
//  - workflow_engine.dart：when 门控升级为表达式级求值（S-4 批次接线）；
//  - capabilities 快照模式对照 Operit buildConditionCapabilitiesSnapshot
//    （platform.* / android.* 等平台能力位）。
library;

/// 求值入口：空表达式恒 true；异常恒 false（宽松失败）。
bool evaluateCondition(String expression, Map<String, Object?> capabilities) {
  final trimmed = expression.trim();
  if (trimmed.isEmpty) return true;
  try {
    final tokens = _tokenize(trimmed);
    final parser = _Parser(tokens);
    final ast = parser.parseExpression();
    final value = ast.eval(capabilities);
    return value.isTruthy;
  } catch (_) {
    // 与 Operit 同口径：条件求值失败按 false 处理（宿主流程不炸）。
    return false;
  }
}

// ---------------------------------------------------------------------------
// Token
// ---------------------------------------------------------------------------

sealed class _Token {
  const _Token();
}

class _Identifier extends _Token {
  final String text;
  const _Identifier(this.text);
}

class _StringLiteral extends _Token {
  final String value;
  const _StringLiteral(this.value);
}

class _NumberLiteral extends _Token {
  final double value;
  const _NumberLiteral(this.value);
}

class _BooleanLiteral extends _Token {
  final bool value;
  const _BooleanLiteral(this.value);
}

class _NullLiteral extends _Token {
  const _NullLiteral();
}

class _Operator extends _Token {
  final String op;
  const _Operator(this.op);
}

class _Punct extends _Token {
  final String ch;
  const _Punct(this.ch);
}

class _Eof extends _Token {
  const _Eof();
}

// ---------------------------------------------------------------------------
// Tokenizer
// ---------------------------------------------------------------------------

List<_Token> _tokenize(String input) {
  final out = <_Token>[];
  var i = 0;
  bool isIdentStart(int c) =>
      (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F;
  bool isIdentPart(int c) =>
      isIdentStart(c) || (c >= 0x30 && c <= 0x39) || c == 0x2E;
  while (true) {
    while (i < input.length && _isWs(input.codeUnitAt(i))) {
      i++;
    }
    if (i >= input.length) {
      out.add(const _Eof());
      return out;
    }
    final c = input[i];
    if (c == '(' || c == ')' || c == '[' || c == ']' || c == ',') {
      out.add(_Punct(c));
      i++;
      continue;
    }
    if (c == '"' || c == "'") {
      // —— 字符串字面量（支持 \n \r \t \\ \' \" 转义，Operit readString）——
      i++;
      final sb = StringBuffer();
      var closed = false;
      while (i < input.length) {
        final ch = input[i];
        if (ch == c) {
          i++;
          closed = true;
          break;
        }
        if (ch == r'\') {
          if (i + 1 >= input.length) {
            throw const FormatException('Unterminated escape');
          }
          final n = input[i + 1];
          switch (n) {
            case 'n':
              sb.write('\n');
            case 'r':
              sb.write('\r');
            case 't':
              sb.write('\t');
            case r'\':
              sb.write(r'\');
            case "'":
              sb.write("'");
            case '"':
              sb.write('"');
            default:
              sb.write(n);
          }
          i += 2;
          continue;
        }
        sb.write(ch);
        i++;
      }
      if (!closed) throw const FormatException('Unterminated string');
      out.add(_StringLiteral(sb.toString()));
      continue;
    }
    final cu = input.codeUnitAt(i);
    if ((cu >= 0x30 && cu <= 0x39) ||
        (c == '.' &&
            i + 1 < input.length &&
            _isDigit(input.codeUnitAt(i + 1)))) {
      // —— 数字字面量（可含一个小数点，Operit readNumber）——
      final start = i;
      var hasDot = false;
      while (i < input.length) {
        final ch = input[i];
        if (_isDigit(ch.codeUnitAt(0))) {
          i++;
        } else if (ch == '.' && !hasDot &&
            i + 1 < input.length &&
            _isDigit(input.codeUnitAt(i + 1))) {
          hasDot = true;
          i++;
        } else {
          break;
        }
      }
      out.add(_NumberLiteral(double.parse(input.substring(start, i))));
      continue;
    }
    if (isIdentStart(cu)) {
      // —— 标识符 / 关键字（true/false/null/in，Operit readIdentifier）——
      final start = i;
      i++;
      while (i < input.length && isIdentPart(input.codeUnitAt(i))) {
        i++;
      }
      final ident = input.substring(start, i);
      switch (ident) {
        case 'true':
          out.add(const _BooleanLiteral(true));
        case 'false':
          out.add(const _BooleanLiteral(false));
        case 'null':
          out.add(const _NullLiteral());
        case 'in':
          out.add(const _Operator('in'));
        default:
          out.add(_Identifier(ident));
      }
      continue;
    }
    // —— 运算符（顺序与 Operit readOperator 一致：&& || == != >= <= > < !）——
    String? op;
    if (input.startsWith('&&', i)) {
      op = '&&';
      i += 2;
    } else if (input.startsWith('||', i)) {
      op = '||';
      i += 2;
    } else if (input.startsWith('==', i)) {
      op = '==';
      i += 2;
    } else if (input.startsWith('!=', i)) {
      op = '!=';
      i += 2;
    } else if (input.startsWith('>=', i)) {
      op = '>=';
      i += 2;
    } else if (input.startsWith('<=', i)) {
      op = '<=';
      i += 2;
    } else if (c == '>') {
      op = '>';
      i++;
    } else if (c == '<') {
      op = '<';
      i++;
    } else if (c == '!') {
      op = '!';
      i++;
    }
    if (op == null) {
      throw FormatException("Unexpected character '$c'");
    }
    out.add(_Operator(op));
  }
}

bool _isWs(int c) => c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;
bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

// ---------------------------------------------------------------------------
// Value（五型 + isTruthy + compareTo，对照 Operit Value 体系）
// ---------------------------------------------------------------------------

abstract class _Value {
  bool get isTruthy;

  /// 与 Operit compareTo 同口径：Num/Bool 数值比较、Str 字典序、
  /// Null/Array 抛 IllegalArgumentException（宽松失败由 evaluate 兜）。
  int compareTo(_Value other);
}

class _BoolV implements _Value {
  final bool value;
  const _BoolV(this.value);
  @override
  bool get isTruthy => value;
  @override
  int compareTo(_Value other) => _toNumOrThrow(this).compareTo(_toNumOrThrow(other));
  double _num() => value ? 1.0 : 0.0;
}

class _NumV implements _Value {
  final double value;
  const _NumV(this.value);
  @override
  bool get isTruthy => value != 0.0 && !value.isNaN;
  @override
  int compareTo(_Value other) => value.compareTo(_toNumOrThrow(other));
}

class _StrV implements _Value {
  final String value;
  const _StrV(this.value);
  @override
  bool get isTruthy => value.isNotEmpty;
  @override
  int compareTo(_Value other) {
    if (other is! _StrV) {
      throw ArgumentError('Cannot compare string to ${other.runtimeType}');
    }
    return value.compareTo(other.value);
  }
}

class _NullV implements _Value {
  const _NullV();
  @override
  bool get isTruthy => false;
  @override
  int compareTo(_Value other) => throw ArgumentError('Cannot compare null');
}

class _ArrayV implements _Value {
  final List<_Value> items;
  const _ArrayV(this.items);
  @override
  bool get isTruthy => items.isNotEmpty;
  @override
  int compareTo(_Value other) => throw ArgumentError('Cannot compare array');
}

double? _otherNum(_Value v) {
  if (v is _NumV) return v.value;
  if (v is _BoolV) return v._num();
  return null;
}

double _toNumOrThrow(_Value v) {
  final n = _otherNum(v);
  if (n == null) {
    throw ArgumentError('Cannot compare ${v.runtimeType} numerically');
  }
  return n;
}

/// 动态值 → Value（对照 Operit Value.fromAny：null/bool/num/String/List/
/// 其它 toString 兜底）。
_Value _ValueOf(Object? v) {
  if (v == null) return const _NullV();
  if (v is _Value) return v;
  if (v is bool) return _BoolV(v);
  if (v is num) return _NumV(v.toDouble());
  if (v is String) return _StrV(v);
  if (v is List) return _ArrayV([for (final e in v) _ValueOf(e)]);
  if (v is Map) return _StrV(v.toString());
  return _StrV(v.toString());
}

// ---------------------------------------------------------------------------
// AST
// ---------------------------------------------------------------------------

abstract class _Expr {
  _Value eval(Map<String, Object?> capabilities);
}

class _LiteralExpr implements _Expr {
  final _Value value;
  const _LiteralExpr(this.value);
  @override
  _Value eval(Map<String, Object?> capabilities) => value;
}

class _IdentifierExpr implements _Expr {
  final String name;
  const _IdentifierExpr(this.name);
  @override
  _Value eval(Map<String, Object?> capabilities) =>
      _ValueOf(capabilities[name]);
}

class _ArrayExpr implements _Expr {
  final List<_Expr> elements;
  const _ArrayExpr(this.elements);
  @override
  _Value eval(Map<String, Object?> capabilities) =>
      _ArrayV([for (final e in elements) e.eval(capabilities)]);
}

class _UnaryExpr implements _Expr {
  final String op;
  final _Expr expr;
  const _UnaryExpr(this.op, this.expr);
  @override
  _Value eval(Map<String, Object?> capabilities) {
    final v = expr.eval(capabilities);
    if (op == '!') return _BoolV(!v.isTruthy);
    throw ArgumentError('Unsupported unary operator: $op');
  }
}

class _BinaryExpr implements _Expr {
  final _Expr left;
  final String op;
  final _Expr right;
  const _BinaryExpr(this.left, this.op, this.right);

  @override
  _Value eval(Map<String, Object?> capabilities) {
    switch (op) {
      case '&&':
        final lv = left.eval(capabilities);
        if (!lv.isTruthy) return const _BoolV(false);
        final rv = right.eval(capabilities);
        return _BoolV(rv.isTruthy);
      case '||':
        final lv = left.eval(capabilities);
        if (lv.isTruthy) return const _BoolV(true);
        final rv = right.eval(capabilities);
        return _BoolV(rv.isTruthy);
      case '==':
        return _BoolV(_valueEquals(left.eval(capabilities), right.eval(capabilities)));
      case '!=':
        return _BoolV(!_valueEquals(left.eval(capabilities), right.eval(capabilities)));
      case '>':
        return _BoolV(_compare(left, right, capabilities) > 0);
      case '>=':
        return _BoolV(_compare(left, right, capabilities) >= 0);
      case '<':
        return _BoolV(_compare(left, right, capabilities) < 0);
      case '<=':
        return _BoolV(_compare(left, right, capabilities) <= 0);
      case 'in':
        final item = left.eval(capabilities);
        final container = right.eval(capabilities);
        final ok = container is _ArrayV &&
            container.items.any((it) => _valueEquals(it, item));
        return _BoolV(ok);
      default:
        throw ArgumentError('Unsupported operator: $op');
    }
  }

  int _compare(_Expr l, _Expr r, Map<String, Object?> capabilities) {
    final lv = l.eval(capabilities);
    final rv = r.eval(capabilities);
    // Num/Bool 数值比较；Str 字典序；Null/Array 抛错（Operit 同口径）。
    if (lv is _StrV || rv is _StrV) {
      return lv.compareTo(rv);
    }
    return _toNumOrThrow(lv).compareTo(_toNumOrThrow(rv));
  }
}

/// 值等价（对照 Operit data class == ：Bool/Num/Str/Null 逐型相等；
/// Num 按 double 相等）。
bool _valueEquals(_Value a, _Value b) {
  if (a is _BoolV || b is _BoolV) {
    if (a is _BoolV && b is _BoolV) return a.value == b.value;
    // Bool 与 Num 交叉比较按数值（Kotlin compareTo 语义的 == 分支只对同型；
    // 与 Operit == 行为一致：不同型判不等）。
    return false;
  }
  if (a is _NumV || b is _NumV) {
    return a is _NumV && b is _NumV && a.value == b.value;
  }
  if (a is _StrV || b is _StrV) {
    return a is _StrV && b is _StrV && a.value == b.value;
  }
  if (a is _NullV && b is _NullV) return true;
  if (a is _ArrayV && b is _ArrayV) {
    if (a.items.length != b.items.length) return false;
    for (var i = 0; i < a.items.length; i++) {
      if (!_valueEquals(a.items[i], b.items[i])) return false;
    }
    return true;
  }
  return false;
}

// ---------------------------------------------------------------------------
// Parser（递归下降，优先级：or → and → equality → relational → unary → primary）
// ---------------------------------------------------------------------------

class _Parser {
  final List<_Token> tokens;
  int pos = 0;
  _Parser(this.tokens);

  _Expr parseExpression() => _parseOr();

  _Expr _parseOr() {
    var left = _parseAnd();
    while (_matchOp('||')) {
      final right = _parseAnd();
      left = _BinaryExpr(left, '||', right);
    }
    return left;
  }

  _Expr _parseAnd() {
    var left = _parseEquality();
    while (_matchOp('&&')) {
      final right = _parseEquality();
      left = _BinaryExpr(left, '&&', right);
    }
    return left;
  }

  _Expr _parseEquality() {
    var left = _parseRelational();
    while (true) {
      if (_matchOp('==')) {
        left = _BinaryExpr(left, '==', _parseRelational());
      } else if (_matchOp('!=')) {
        left = _BinaryExpr(left, '!=', _parseRelational());
      } else {
        return left;
      }
    }
  }

  _Expr _parseRelational() {
    var left = _parseUnary();
    while (true) {
      if (_matchOp('>=')) {
        left = _BinaryExpr(left, '>=', _parseUnary());
      } else if (_matchOp('<=')) {
        left = _BinaryExpr(left, '<=', _parseUnary());
      } else if (_matchOp('>')) {
        left = _BinaryExpr(left, '>', _parseUnary());
      } else if (_matchOp('<')) {
        left = _BinaryExpr(left, '<', _parseUnary());
      } else if (_matchOp('in')) {
        left = _BinaryExpr(left, 'in', _parseUnary());
      } else {
        return left;
      }
    }
  }

  _Expr _parseUnary() {
    if (_matchOp('!')) {
      return _UnaryExpr('!', _parseUnary());
    }
    return _parsePrimary();
  }

  _Expr _parsePrimary() {
    final t = _peek();
    if (t is _BooleanLiteral) {
      pos++;
      return _LiteralExpr(_BoolV(t.value));
    }
    if (t is _NullLiteral) {
      pos++;
      return const _LiteralExpr(_NullV());
    }
    if (t is _NumberLiteral) {
      pos++;
      return _LiteralExpr(_NumV(t.value));
    }
    if (t is _StringLiteral) {
      pos++;
      return _LiteralExpr(_StrV(t.value));
    }
    if (t is _Identifier) {
      pos++;
      return _IdentifierExpr(t.text);
    }
    if (t is _Punct) {
      if (t.ch == '(') {
        pos++;
        final inner = parseExpression();
        _expectPunct(')');
        return inner;
      }
      if (t.ch == '[') {
        pos++;
        final elements = <_Expr>[];
        if (!_checkPunct(']')) {
          elements.add(parseExpression());
          while (_matchPunct(',')) {
            elements.add(parseExpression());
          }
        }
        _expectPunct(']');
        return _ArrayExpr(elements);
      }
    }
    throw FormatException('Unexpected token: $t');
  }

  _Token _peek() =>
      pos < tokens.length ? tokens[pos] : const _Eof();

  bool _matchOp(String op) {
    final t = _peek();
    if (t is _Operator && t.op == op) {
      pos++;
      return true;
    }
    return false;
  }

  bool _matchPunct(String ch) {
    final t = _peek();
    if (t is _Punct && t.ch == ch) {
      pos++;
      return true;
    }
    return false;
  }

  bool _checkPunct(String ch) {
    final t = _peek();
    return t is _Punct && t.ch == ch;
  }

  void _expectPunct(String ch) {
    if (!_matchPunct(ch)) {
      throw FormatException("Expected '$ch'");
    }
  }
}