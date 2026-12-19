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
