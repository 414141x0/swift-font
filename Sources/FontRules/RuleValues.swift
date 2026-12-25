// FontRules/RuleValues.swift
// Comparing values, and computing with them.

import FontCore
import FontShaper

/// Something to do with two values.
package enum RuleOperator: Sendable {
    case equal, notEqual, less, lessOrEqual, more, moreOrEqual, contains, containsNot
    /// Like `contains`, but texts have to be the same.
    case lists
    case or, and, plus, minus, times, divide

    var isComparison: Bool { switch self { case .or, .and, .plus, .minus, .times, .divide: false; default: true } }
}

extension PatternValue {
    /// The value in a form that can be used together with `o`, if there is one.
    private func promoted(for o: Self) -> Self {
        switch (self, o) {
        case (.integer(let v), .range): .range(Double(v), Double(v))
        case (.integer(let v), _): .number(Double(v))
        case (.number(let v), .range): .range(v, v)
        case (.none, .matrix): .matrix(.identity)
        case (.none, .languages): .languages(LanguageSet())
        case (.none, .characters): .characters(CharacterCoverage())
        case (.text(let v), .languages): .languages(LanguageSet([v]))
        default: self
        }
    }

    package func compare(_ op: RuleOperator, _ o: Self, skipsBlanks: Bool = false) -> Bool {
        func order<V: Comparable>(_ a: V, _ b: V) -> Bool {
            switch op {
            case .equal, .contains, .lists: a == b
            case .notEqual, .containsNot: a != b
            case .less: a < b
            case .lessOrEqual: a <= b
            case .more: a > b
            case .moreOrEqual: a >= b
            default: false
            }
        }
        /// For values that are the same or not, and may contain each other.
        func sets(_ isEqual: Bool, _ contains: @autoclosure () -> Bool) -> Bool {
            switch op {
            case .equal: isEqual
            case .notEqual: !isEqual
            case .contains, .lists: contains()
            case .containsNot: !contains()
            default: false
            }
        }
        switch (self, o) {
        case (.none, .none): return op == .equal || op == .contains || op == .lists
        case (.integer(let a), .integer(let b)): return order(a, b)
        case (.number(let a), .number(let b)): return order(a, b)
        case (.flag(let a), .flag(let b)):
            switch op {
            case .less: return a != b && b == .any
            case .lessOrEqual: return a == b || b == .any
            case .more: return a != b && a == .any
            case .moreOrEqual: return a == b || a == .any
            default: return sets(a == b, a == b || a == .any)
            }
        case (.text(let a), .text(let b)):
            return op == .contains || op == .containsNot ? FontRules::contains(a, b) == (op == .contains) : sets(isSame(a, b, skipsBlanks: skipsBlanks), isSame(a, b, skipsBlanks: skipsBlanks))
        case (.matrix(let a), .matrix(let b)): return sets(a == b, a == b)
        case (.characters(let a), .characters(let b)): return sets(a == b, b.isSubset(of: a))
        case (.languages(let a), .languages(let b)): return sets(a == b, a.isSuperset(of: b))
        case (.range(let a, let b), .range(let c, let d)):
            switch op {
            case .less: return b < c
            case .lessOrEqual: return b <= c
            case .more: return a > d
            case .moreOrEqual: return a >= d
            default: return sets(a == c && b == d, a >= c && b <= d)
            }
        default:
            let a = promoted(for: o), b = o.promoted(for: a)
            return a.isSameKind(as: b) ? a.compare(op, b, skipsBlanks: skipsBlanks) : op == .notEqual || op == .containsNot
        }
    }

    private func isSameKind(as o: Self) -> Bool {
        switch (self, o) {
        case (.none, .none), (.integer, .integer), (.number, .number), (.text, .text), (.flag, .flag), (.matrix, .matrix), (.characters, .characters), (.languages, .languages), (.range, .range): true
        default: false
        }
    }

    func compute(_ op: RuleOperator, _ o: Self) -> Self {
        let a = promoted(for: o), b = o.promoted(for: a)
        switch (a, op, b) {
        case (.number(let a), _, .number(let b)):
            let v: Double
            switch op {
            case .plus: v = a + b
            case .minus: v = a - b
            case .times: v = a * b
            case .divide: v = a / b
            default: return .none
            }
            return Int32(exactly: v).map { .integer(Int($0)) } ?? .number(v)
        case (.flag(let a), .or, .flag(let b)): return .flag(a != .off || b != .off ? .on : .off)
        case (.flag(let a), .and, .flag(let b)): return .flag(a != .off && b != .off ? .on : .off)
        case (.text(let a), .plus, .text(let b)): return .text(a + b)
        case (.matrix(let a), .times, .matrix(let b)): return .matrix(a * b)
        case (.characters(var a), .plus, .characters(let b)): a.formUnion(b); return .characters(a)
        case (.characters(var a), .minus, .characters(let b)): a.subtract(b); return .characters(a)
        case (.languages(var a), .plus, .languages(let b)): a.formUnion(b); return .languages(a)
        case (.languages(var a), .minus, .languages(let b)): a.subtract(b); return .languages(a)
        default: return .none
        }
    }
}

// MARK: - Expressions

/// Which patterns a rule is for: what was asked for, a font that was found for it, or a font that has just been looked at.
public enum RuleTarget: Sendable { case pattern, font, scan }

/// Something that a rule computes.
indirect enum RuleExpression: Sendable {
    case value(PatternValue)
    /// A word, whose meaning depends on what it is compared with.
    case constant(String)
    /// The first value of a property, of what was asked for if `target` says so.
    case property(FontProperty, target: RuleTarget?)
    case matrix([RuleExpression])
    case choice(RuleExpression, RuleExpression, RuleExpression)
    case binary(RuleOperator, RuleExpression, RuleExpression)
    case not(RuleExpression)
    case rounded(FloatingPointRoundingRule, RuleExpression)

    /// `font` is the pattern at hand, and `request` what was asked for if that's something else.
    func evaluate(for property: FontProperty, _ target: RuleTarget, _ font: FontPattern, _ request: FontPattern?) -> PatternValue {
        func value(_ e: Self) -> PatternValue { e.evaluate(for: property, target, font, request) }
        switch self {
        case .value(let v): return v
        case .constant(let word): return property.value(named: word).map { .integer($0) } ?? .none
        case .property(let p, let of):
            if target == .font, of == .pattern { return request?.first(p) ?? .none }
            return target == .pattern && of == .font ? .none : font.first(p) ?? .none
        case .matrix(let parts):
            let v = parts.compactMap { value($0).number }
            return v.count == 4 ? .matrix(RuleMatrix(xx: v[0], xy: v[1], yx: v[2], yy: v[3])) : .none
        case .choice(let condition, let a, let b):
            guard case .flag(let isOn) = value(condition) else { return .none }
            return value(isOn != .off ? a : b)
        case .binary(let op, let a, let b): return op.isComparison ? .flag(value(a).compare(op, value(b)) ? .on : .off) : value(a).compute(op, value(b))
        case .not(let e): if case .flag(let v) = value(e) { return .flag(v == .off ? .on : .off) }; return .none
        case .rounded(let rule, let e):
            let v = value(e)
            if case .number(let n) = v { return Int32(exactly: n.rounded(rule)).map { .integer(Int($0)) } ?? .none }
            if case .integer = v { return v }
            return .none
        }
    }
}
