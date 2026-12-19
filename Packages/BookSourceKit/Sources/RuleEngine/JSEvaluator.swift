#if canImport(JavaScriptCore)
import Foundation
import JavaScriptCore
import SwiftSoup

/// Runs a book source's JS (`<js>`, `@js:`, `{{ }}`) the way Legado's Rhino setup does: the
/// script's last expression is its result, and it sees `result`, `baseUrl`, `src`, `key`, `page`,
/// `title` plus the `java` bridge and the `source`/`book`/`chapter`/`cookie`/`cache` objects
/// (see `JSBridge.swift` for what each offers).
///
/// One evaluator (and one `JSContext`) per `RuleEvaluationContext`, i.e. per page of extraction,
/// used from one task at a time. The source's `jsLib` is evaluated once when it's created.
final class JSEvaluator {
    unowned let context: RuleEvaluationContext
    let jsContext: JSContext
    private var lastException: String?

    init(context: RuleEvaluationContext) {
        self.context = context
        self.jsContext = JSContext()!
        jsContext.exceptionHandler = { [weak self] _, exception in
            self?.lastException = exception?.toString() ?? "unknown JavaScriptCore error"
        }
        JSBridge.install(into: self)
        _ = jsContext.evaluateScript(Self.compatibilityShim)
        lastException = nil
        if let jsLib = context.source?.jsLib, !jsLib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // A jsLib may be a JSON map of {name: url-or-code}; only inline code is supported.
            if !jsLib.trimmingCharacters(in: .whitespaces).hasPrefix("{") {
                _ = jsContext.evaluateScript(jsLib)
                if let failure = lastException {
                    context.log("jsLib 执行出错: \(failure)")
                    lastException = nil
                }
            }
        }
    }

    /// Legado runs scripts in Rhino, where `result` lists are Java Lists, many strings are Java
    /// Strings, and `org.jsoup...`/`Packages.java...` reach real Java classes. These shims cover
    /// the parts real sources lean on: List/String methods (toArray, size, get, equals, contains,
    /// Java-regex replaceAll, ...), Jsoup's Elements helpers on arrays, `org.jsoup.Jsoup.parse`,
    /// and URLEncoder/URLDecoder/String through `Packages`, `java.net`/`java.lang` and
    /// `JavaImporter`.
    static let compatibilityShim = #"""
    (function () {
      function def(proto, name, fn) {
        if (!(name in proto)) Object.defineProperty(proto, name, { value: fn, writable: true, configurable: true, enumerable: false });
      }
      var A = Array.prototype, S = String.prototype;
      def(A, 'toArray', function () { return this; });
      def(A, 'size', function () { return this.length; });
      def(A, 'get', function (i) { return this[i]; });
      def(A, 'isEmpty', function () { return this.length === 0; });
      def(A, 'contains', function (x) { return this.indexOf(x) >= 0; });
      def(A, 'add', function (x) { this.push(x); return true; });
      def(A, 'first', function () { return this.length ? this[0] : null; });
      def(A, 'last', function () { return this.length ? this[this.length - 1] : null; });
      def(A, 'text', function () { return this.map(function (e) { return e && e.text ? e.text() : String(e); }).join(' '); });
      def(A, 'eachText', function () { return this.map(function (e) { return e && e.text ? e.text() : String(e); }); });
      def(A, 'html', function () { return this.map(function (e) { return e && e.html ? e.html() : String(e); }).join('\n'); });
      def(A, 'outerHtml', function () { return this.map(function (e) { return e && e.outerHtml ? e.outerHtml() : String(e); }).join('\n'); });
      def(A, 'attr', function (n) { for (var i = 0; i < this.length; i++) { var v = this[i] && this[i].attr ? this[i].attr(n) : ''; if (v) return v; } return ''; });
      def(A, 'eachAttr', function (n) { return this.map(function (e) { return e && e.attr ? e.attr(n) : ''; }); });
      def(A, 'select', function (css) { var out = []; this.forEach(function (e) { if (e && e.select) out = out.concat(e.select(css)); }); return out; });
      def(S, 'equals', function (o) { return String(this) === String(o); });
      def(S, 'equalsIgnoreCase', function (o) { return String(this).toLowerCase() === String(o).toLowerCase(); });
      def(S, 'contains', function (s) { return String(this).indexOf(String(s)) >= 0; });
      def(S, 'isEmpty', function () { return this.length === 0; });
      def(S, 'isBlank', function () { return String(this).trim().length === 0; });
      def(S, 'matches', function (re) { return new RegExp('^(?:' + re + ')$').test(String(this)); });
      def(S, 'replaceFirst', function (re, rep) { return String(this).replace(new RegExp(re), rep); });
      def(S, 'getBytes', function () { return java.strToBytes(String(this)); });
      def(S, 'toCharArray', function () { return String(this).split(''); });
      var nativeReplaceAll = S.replaceAll;
      Object.defineProperty(S, 'replaceAll', { configurable: true, writable: true, enumerable: false, value: function (a, b) {
        // Rhino has no JS replaceAll, so sources only ever reach Java's: the pattern is a regex.
        if (a instanceof RegExp) return nativeReplaceAll.call(this, a, b);
        return String(this).replace(new RegExp(String(a), 'g'), b);
      } });
      var URLEncoder = { encode: function (s, e) { return java.encodeURI(String(s), e ? String(e) : 'UTF-8'); } };
      var URLDecoder = { decode: function (s) { return decodeURIComponent(String(s).replace(/\+/g, ' ')); } };
      var JString = function (s) { return String(s); };
      var Jsoup = { parse: function (html) { return java.__parseHtml(String(html)); } };
      var classes = { URLEncoder: URLEncoder, URLDecoder: URLDecoder, String: JString, Jsoup: Jsoup };
      this.Packages = { java: { net: { URLEncoder: URLEncoder, URLDecoder: URLDecoder }, lang: { String: JString } }, org: { jsoup: { Jsoup: Jsoup } } };
      this.org = this.Packages.org;
      this.JavaImporter = function () { return classes; };
      if (typeof java !== 'undefined') { java.net = this.Packages.java.net; java.lang = this.Packages.java.lang; }
    }).call(this);
    """#

    func evaluate(_ code: String, result: Any?) throws -> Any? {
        let global = jsContext.globalObject!
        global.setObject(result ?? NSNull(), forKeyedSubscript: "result" as NSString)
        global.setObject(context.baseURL, forKeyedSubscript: "baseUrl" as NSString)
        global.setObject(context.rawBody ?? "", forKeyedSubscript: "src" as NSString)
        global.setObject(context.key ?? "", forKeyedSubscript: "key" as NSString)
        global.setObject(context.page ?? 1, forKeyedSubscript: "page" as NSString)
        global.setObject(context.chapter["title"] ?? "", forKeyedSubscript: "title" as NSString)
        JSBridge.refreshObjects(in: self)

        lastException = nil
        let value = jsContext.evaluateScript(code)
        if let failure = lastException {
            lastException = nil
            throw RuleEngineError.invalidRule("JS 执行出错: \(failure)")
        }
        return Self.unwrap(value)
    }

    /// Calls a JS function value (e.g. a callback handed to the bridge).
    func call(_ function: JSValue, with arguments: [Any]) -> Any? {
        Self.unwrap(function.call(withArguments: arguments))
    }

    static func unwrap(_ value: JSValue?) -> Any? {
        guard let value, !value.isUndefined, !value.isNull else { return nil }
        if value.isString { return value.toString() }
        if value.isBoolean { return NSNumber(value: value.toBool()) }
        if value.isNumber { return value.toNumber() }
        if value.isArray { return value.toArray() }
        // Wrapped bridge objects (elements, responses) stringify through their toString().
        if value.hasProperty("toString"), value.forProperty("__bridge")?.toBool() == true {
            return value.invokeMethod("toString", withArguments: [])?.toString()
        }
        if value.isObject, let object = value.toObject() {
            if let dict = object as? [String: Any] { return dict }
            if let array = object as? [Any] { return array }
            return value.toString()
        }
        return value.toString()
    }
}
#endif
