#if canImport(JavaScriptCore)
import Foundation
import JavaScriptCore
import SwiftSoup
import NetworkClient

/// The objects a source's JS sees -- Legado's `java` (AnalyzeRule + JsExtensions), `source`,
/// `book`, `chapter`, `cookie` and `cache` -- covering the calls real sources actually make
/// (measured across ~2,600 public text sources: getString/put/get/ajax/md5Encode/log/base64/
/// timeFormat/t2s/getElements/crypto/cookies come first). Things that can't work here (opening
/// a browser, Rhino's direct Java class access) log and return empty values instead of throwing,
/// so one exotic call doesn't sink an otherwise working rule.
enum JSBridge {
    typealias Block = @convention(block) () -> Any

    static func install(into evaluator: JSEvaluator) {
        let js = evaluator.jsContext
        let global = js.globalObject!
        global.setObject(makeJava(evaluator), forKeyedSubscript: "java" as NSString)
        global.setObject(makeSource(evaluator), forKeyedSubscript: "source" as NSString)
        global.setObject(JSValue(newObjectIn: js), forKeyedSubscript: "book" as NSString)
        global.setObject(JSValue(newObjectIn: js), forKeyedSubscript: "chapter" as NSString)
        global.setObject(makeCookie(evaluator), forKeyedSubscript: "cookie" as NSString)
        global.setObject(makeCache(evaluator), forKeyedSubscript: "cache" as NSString)
        refreshObjects(in: evaluator)
    }

    /// Re-syncs `book`/`chapter`/`source` properties with the context before each evaluation.
    static func refreshObjects(in evaluator: JSEvaluator) {
        let js = evaluator.jsContext
        let context = evaluator.context
        let global = js.globalObject!

        if let book = global.forProperty("book") {
            for (key, value) in context.book { book.setObject(value, forKeyedSubscript: key as NSString) }
            installVariableMethods(on: book, evaluator: evaluator) { $0.bookScope }
            define(book, "setReverseToc") { _ in NSNull() }
            define(book, "getUseReplaceRule") { _ in false }
        }
        if let chapter = global.forProperty("chapter") {
            for (key, value) in context.chapter { chapter.setObject(value, forKeyedSubscript: key as NSString) }
            installVariableMethods(on: chapter, evaluator: evaluator) { $0.chapterScope }
        }
        if let source = global.forProperty("source"), let model = context.source {
            source.setObject(model.bookSourceUrl, forKeyedSubscript: "bookSourceUrl" as NSString)
            source.setObject(model.bookSourceUrl, forKeyedSubscript: "key" as NSString)
            source.setObject(model.bookSourceName, forKeyedSubscript: "bookSourceName" as NSString)
            source.setObject(model.bookSourceGroup ?? "", forKeyedSubscript: "bookSourceGroup" as NSString)
            source.setObject(model.bookSourceComment ?? "", forKeyedSubscript: "bookSourceComment" as NSString)
            source.setObject(model.loginUrl ?? "", forKeyedSubscript: "loginUrl" as NSString)
            source.setObject(model.header ?? "", forKeyedSubscript: "header" as NSString)
        }
    }

    // MARK: - java

    private static func makeJava(_ evaluator: JSEvaluator) -> JSValue {
        let js = evaluator.jsContext
        let java = JSValue(newObjectIn: js)!
        weak var weakEvaluator = evaluator

        func ctx() -> RuleEvaluationContext? { weakEvaluator?.context }

        // Rules against the current content.
        define(java, "getString") { args in
            guard let ctx = ctx(), let rule = str(args, 0) else { return "" }
            let value = (try? RuleEngine.extractString(rule, from: currentContent(ctx), context: ctx)) ?? nil
            if bool(args, 1), let value { return URLResolver.resolve(value, against: ctx.baseURL) }
            return value ?? ""
        }
        define(java, "getStringList") { args in
            guard let ctx = ctx(), let rule = str(args, 0) else { return [String]() }
            return (try? RuleEngine.extractStringList(rule, from: currentContent(ctx), context: ctx)) ?? []
        }
        define(java, "getElements") { args in
            guard let evaluator = weakEvaluator, let rule = str(args, 0) else { return [Any]() }
            let ctx = evaluator.context
            let items = (try? RuleEngine.extractItems(rule, from: currentContent(ctx), context: ctx)) ?? []
            return items.map { wrap($0, evaluator: evaluator) }
        }
        define(java, "getElement") { args in
            guard let evaluator = weakEvaluator, let rule = str(args, 0) else { return NSNull() }
            let ctx = evaluator.context
            let items = (try? RuleEngine.extractItems(rule, from: currentContent(ctx), context: ctx)) ?? []
            return items.first.map { wrap($0, evaluator: evaluator) } ?? NSNull()
        }
        define(java, "__parseHtml") { args in
            guard let evaluator = weakEvaluator, let document = try? SwiftSoup.parse(str(args, 0) ?? "", evaluator.context.baseURL) else {
                return NSNull()
            }
            return wrapElement(document, evaluator: evaluator)
        }
        define(java, "setContent") { args in
            guard let ctx = ctx() else { return NSNull() }
            if let base = str(args, 1) { ctx.baseURL = base }
            let value = args.first.flatMap { JSEvaluator.unwrap($0) }
            ctx.currentContent = try? PipelineValue.js(value).asContent(baseURL: ctx.baseURL)
            return NSNull()
        }

        // Variables.
        define(java, "put") { args in
            guard let ctx = ctx(), let key = str(args, 0) else { return "" }
            let value = args.count > 1 ? PipelineValue.string(from: JSEvaluator.unwrap(args[1])) : ""
            ctx.variables.put(key, value, scope: ctx.variableScope)
            return value
        }
        define(java, "get") { args in
            guard let evaluator = weakEvaluator, let first = str(args, 0) else { return "" }
            let ctx = evaluator.context
            // java.get(url, headers) is an HTTP GET; java.get(key) reads a variable.
            if args.count >= 2, args[1].isObject, !args[1].isNull {
                let headers = stringMap(args[1])
                return makeResponse(fetch(first, method: "GET", headers: headers, body: nil, context: ctx), evaluator: evaluator)
            }
            return ctx.variables.get(first, scope: ctx.variableScope) ?? ""
        }

        // HTTP.
        define(java, "ajax") { args in
            guard let ctx = ctx() else { return "" }
            let target = args.first.flatMap { $0.isArray ? $0.atIndex(0) : $0 }
            guard let url = target.flatMap({ $0.isUndefined ? nil : $0.toString() }) else { return "" }
            return request(url, context: ctx)?.body ?? ""
        }
        define(java, "ajaxAll") { args in
            guard let evaluator = weakEvaluator, let list = args.first, list.isArray else { return [Any]() }
            let urls = (list.toArray() ?? []).map { "\($0)" }
            return urls.map { makeResponse(request($0, context: evaluator.context), evaluator: evaluator) }
        }
        define(java, "connect") { args in
            guard let evaluator = weakEvaluator, let url = str(args, 0) else { return NSNull() }
            var response = request(url, context: evaluator.context)
            if response == nil, let headerText = str(args, 1), let headers = jsonStringMap(headerText) {
                response = fetch(url, method: "GET", headers: headers, body: nil, context: evaluator.context)
            }
            return makeResponse(response, evaluator: evaluator)
        }
        define(java, "post") { args in
            guard let evaluator = weakEvaluator, let url = str(args, 0) else { return NSNull() }
            let headers = args.count > 2 ? stringMap(args[2]) : [:]
            return makeResponse(fetch(url, method: "POST", headers: headers, body: str(args, 1), context: evaluator.context), evaluator: evaluator)
        }
        define(java, "head") { args in
            guard let evaluator = weakEvaluator, let url = str(args, 0) else { return NSNull() }
            let headers = args.count > 1 ? stringMap(args[1]) : [:]
            return makeResponse(fetch(url, method: "HEAD", headers: headers, body: nil, context: evaluator.context), evaluator: evaluator)
        }
        define(java, "cacheFile") { args in
            guard let ctx = ctx(), let url = str(args, 0) else { return "" }
            return request(url, context: ctx)?.body ?? ""
        }
        define(java, "getCookie") { args in
            guard let tag = str(args, 0) else { return "" }
            let cookie = CookieJar.cookieString(for: tag)
            if let key = str(args, 1) { return CookieJar.value(of: key, in: cookie) ?? "" }
            return cookie
        }

        // Logging.
        for name in ["log", "logType", "toast", "longToast"] {
            define(java, name) { args in
                let value = args.first.flatMap { JSEvaluator.unwrap($0) }
                ctx()?.log(PipelineValue.string(from: value))
                return args.first ?? NSNull()
            }
        }

        // Encoding.
        define(java, "md5Encode") { args in hex(JSCrypto.digest(Data((str(args, 0) ?? "").utf8), algorithm: "MD5")) }
        define(java, "md5Encode16") { args in
            let full = hex(JSCrypto.digest(Data((str(args, 0) ?? "").utf8), algorithm: "MD5"))
            return full.count == 32 ? String(full.dropFirst(8).prefix(16)) : full
        }
        define(java, "digestHex") { args in hex(JSCrypto.digest(Data((str(args, 0) ?? "").utf8), algorithm: str(args, 1) ?? "MD5")) }
        define(java, "digestBase64Str") { args in
            JSCrypto.digest(Data((str(args, 0) ?? "").utf8), algorithm: str(args, 1) ?? "MD5")?.base64EncodedString() ?? ""
        }
        define(java, "HMacHex") { args in
            hex(JSCrypto.hmac(Data((str(args, 0) ?? "").utf8), algorithm: str(args, 1) ?? "HmacSHA256", key: bytes(args, 2)))
        }
        define(java, "HMacBase64") { args in
            JSCrypto.hmac(Data((str(args, 0) ?? "").utf8), algorithm: str(args, 1) ?? "HmacSHA256", key: bytes(args, 2))?.base64EncodedString() ?? ""
        }
        define(java, "base64Decode") { args in
            guard let data = base64Data(str(args, 0) ?? "") else { return "" }
            return decodeText(data, charset: args.count > 1 && args[1].isString ? args[1].toString() : nil)
        }
        define(java, "base64DecodeToByteArray") { args in signedBytes(base64Data(str(args, 0) ?? "") ?? Data()) }
        define(java, "base64Encode") { args in Data((str(args, 0) ?? "").utf8).base64EncodedString() }
        define(java, "base64EncodeToString") { args in bytes(args, 0).base64EncodedString() }
        define(java, "hexDecodeToString") { args in decodeText(hexData(str(args, 0) ?? ""), charset: nil) }
        define(java, "hexDecodeToByteArray") { args in signedBytes(hexData(str(args, 0) ?? "")) }
        define(java, "hexEncodeToString") { args in hex(Data((str(args, 0) ?? "").utf8)) }
        define(java, "strToBytes") { args in
            let text = str(args, 0) ?? ""
            let charset = str(args, 1)
            if let kind = LegacyTextEncoding.kind(forCharset: charset), let data = LegacyTextEncoding.encode(text, as: kind) {
                return signedBytes(data)
            }
            return signedBytes(Data(text.utf8))
        }
        define(java, "bytesToStr") { args in decodeText(bytes(args, 0), charset: str(args, 1)) }
        define(java, "encodeURI") { args in formEncode(str(args, 0) ?? "", charset: str(args, 1)) }
        define(java, "utf8ToGbk") { args in str(args, 0) ?? "" }
        define(java, "randomUUID") { _ in UUID().uuidString.lowercased() }
        define(java, "androidId") { _ in "a1b2c3d4e5f60718" }
        define(java, "getWebViewUA") { _ in
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"
        }

        // Time.
        define(java, "timeFormat") { args in
            guard let millis = number(args, 0) else { return str(args, 0) ?? "" }
            return format(Date(timeIntervalSince1970: millis / 1000), pattern: "yyyy/MM/dd HH:mm", timeZone: .current)
        }
        define(java, "timeFormatUTC") { args in
            guard let millis = number(args, 0) else { return "" }
            let hours = number(args, 2) ?? 0
            let zone = TimeZone(secondsFromGMT: Int(hours * 3600)) ?? .current
            return format(Date(timeIntervalSince1970: millis / 1000), pattern: str(args, 1) ?? "yyyy-MM-dd HH:mm:ss", timeZone: zone)
        }

        // Text.
        define(java, "t2s") { args in
            let text = str(args, 0) ?? ""
            return ctx()?.convertChinese?(text, true) ?? text
        }
        define(java, "s2t") { args in
            let text = str(args, 0) ?? ""
            return ctx()?.convertChinese?(text, false) ?? text
        }
        define(java, "toNumChapter") { args in ChineseNumber.numberingChapter(str(args, 0) ?? "") }
        define(java, "htmlFormat") { args in
            let html = str(args, 0) ?? ""
            return (try? SwiftSoup.parse(html).text()) ?? html
        }

        // Ciphers.
        define(java, "createSymmetricCrypto") { args in
            makeCipher(transformation: str(args, 0) ?? "AES/ECB/PKCS5Padding", key: bytes(args, 1),
                       iv: args.count > 2 ? bytes(args, 2) : nil, evaluator: weakEvaluator)
        }
        for (name, algorithm) in [("aes", "AES"), ("des", "DES"), ("tripleDES", "DESede")] {
            define(java, "\(name)DecodeToString") { args in decryptString(args, defaultAlgorithm: algorithm) }
            define(java, "\(name)Base64DecodeToString") { args in decryptString(args, defaultAlgorithm: algorithm) }
            // The *Args* / *Str variants take (data, key, mode, padding, iv).
            for suffix in ["DecodeArgsBase64Str", "DecodeStr", "DecodeArgsHexStr"] {
                define(java, "\(name)\(suffix)") { args in
                    let (transformation, key, iv) = separateCipherArgs(args, algorithm: algorithm)
                    let input = textToCipherBytes(str(args, 0) ?? "")
                    return decodeText(JSCrypto.crypt(input, transformation: transformation, key: key, iv: iv, encrypt: false) ?? Data(), charset: nil)
                }
            }
            for suffix in ["EncodeBase64Str", "EncodeArgsBase64Str"] {
                define(java, "\(name)\(suffix)") { args in
                    let (transformation, key, iv) = separateCipherArgs(args, algorithm: algorithm)
                    return JSCrypto.crypt(Data((str(args, 0) ?? "").utf8), transformation: transformation, key: key, iv: iv, encrypt: true)?
                        .base64EncodedString() ?? ""
                }
            }
            define(java, "\(name)EncodeHexStr") { args in
                let (transformation, key, iv) = separateCipherArgs(args, algorithm: algorithm)
                return hex(JSCrypto.crypt(Data((str(args, 0) ?? "").utf8), transformation: transformation, key: key, iv: iv, encrypt: true))
            }
            define(java, "\(name)EncodeToBase64String") { args in
                let (transformation, key, iv) = cipherArgs(args, defaultAlgorithm: algorithm)
                return JSCrypto.crypt(Data((str(args, 0) ?? "").utf8), transformation: transformation, key: key, iv: iv, encrypt: true)?
                    .base64EncodedString() ?? ""
            }
            define(java, "\(name)EncodeToString") { args in
                let (transformation, key, iv) = cipherArgs(args, defaultAlgorithm: algorithm)
                return hex(JSCrypto.crypt(Data((str(args, 0) ?? "").utf8), transformation: transformation, key: key, iv: iv, encrypt: true))
            }
        }

        // Can't work here: no browser, no app UI to refresh.
        for name in ["startBrowser", "startBrowserAwait", "webView", "webViewGetSource", "webViewGetOverrideUrl",
                     "getVerificationCode", "refreshExplore", "reGetBook", "refreshTocUrl", "importScript",
                     "downloadFile", "openUrl", "showReadingBrowser"] {
            define(java, name) { _ in
                ctx()?.log("java.\(name) 在拾光中不可用")
                return name == "startBrowserAwait" ? makeResponse(nil, evaluator: weakEvaluator) : ""
            }
        }
        return java
    }

    // MARK: - source / book / chapter / cookie / cache

    private static func makeSource(_ evaluator: JSEvaluator) -> JSValue {
        let source = JSValue(newObjectIn: evaluator.jsContext)!
        weak var weakEvaluator = evaluator
        define(source, "getKey") { _ in weakEvaluator?.context.source?.bookSourceUrl ?? "" }
        define(source, "getTag") { _ in weakEvaluator?.context.source?.bookSourceName ?? "" }
        define(source, "getVariable") { _ in
            guard let ctx = weakEvaluator?.context else { return "" }
            return ctx.variables.get("__variable", scope: ctx.sourceScope) ?? ""
        }
        define(source, "setVariable") { args in
            guard let ctx = weakEvaluator?.context else { return NSNull() }
            ctx.variables.put("__variable", str(args, 0), scope: ctx.sourceScope)
            return NSNull()
        }
        define(source, "get") { args in
            guard let ctx = weakEvaluator?.context, let key = str(args, 0) else { return "" }
            return ctx.variables.get(key, scope: ctx.sourceScope) ?? ""
        }
        define(source, "put") { args in
            guard let ctx = weakEvaluator?.context, let key = str(args, 0) else { return "" }
            let value = str(args, 1) ?? ""
            ctx.variables.put(key, value, scope: ctx.sourceScope)
            return value
        }
        define(source, "getHeaderMap") { _ in weakEvaluator?.context.source?.parsedHeaders() ?? [:] }
        define(source, "getLoginHeader") { _ in
            guard let ctx = weakEvaluator?.context else { return "" }
            return ctx.variables.get("__loginHeader", scope: ctx.sourceScope) ?? ""
        }
        define(source, "getLoginHeaderMap") { _ in
            guard let ctx = weakEvaluator?.context else { return [String: String]() }
            return jsonStringMap(ctx.variables.get("__loginHeader", scope: ctx.sourceScope) ?? "") ?? [:]
        }
        define(source, "putLoginHeader") { args in
            guard let ctx = weakEvaluator?.context else { return NSNull() }
            ctx.variables.put("__loginHeader", str(args, 0), scope: ctx.sourceScope)
            return NSNull()
        }
        define(source, "removeLoginHeader") { _ in
            guard let ctx = weakEvaluator?.context else { return NSNull() }
            ctx.variables.put("__loginHeader", nil, scope: ctx.sourceScope)
            return NSNull()
        }
        define(source, "getLoginInfo") { _ in
            guard let ctx = weakEvaluator?.context else { return "" }
            return ctx.variables.get("__loginInfo", scope: ctx.sourceScope) ?? ""
        }
        define(source, "getLoginInfoMap") { _ in
            guard let ctx = weakEvaluator?.context else { return [String: String]() }
            return jsonStringMap(ctx.variables.get("__loginInfo", scope: ctx.sourceScope) ?? "") ?? [:]
        }
        define(source, "putLoginInfo") { args in
            guard let ctx = weakEvaluator?.context else { return false }
            ctx.variables.put("__loginInfo", str(args, 0), scope: ctx.sourceScope)
            return true
        }
        return source
    }

    private static func installVariableMethods(
        on object: JSValue, evaluator: JSEvaluator, scope: @escaping (RuleEvaluationContext) -> String
    ) {
        weak var weakEvaluator = evaluator
        define(object, "getVariable") { args in
            guard let ctx = weakEvaluator?.context else { return "" }
            return ctx.variables.get(str(args, 0) ?? "__variable", scope: scope(ctx)) ?? ""
        }
        define(object, "putVariable") { args in
            guard let ctx = weakEvaluator?.context, let key = str(args, 0) else { return NSNull() }
            ctx.variables.put(key, str(args, 1), scope: scope(ctx))
            return NSNull()
        }
        define(object, "setVariable") { args in
            guard let ctx = weakEvaluator?.context else { return NSNull() }
            ctx.variables.put("__variable", str(args, 0), scope: scope(ctx))
            return NSNull()
        }
    }

    private static func makeCookie(_ evaluator: JSEvaluator) -> JSValue {
        let cookie = JSValue(newObjectIn: evaluator.jsContext)!
        define(cookie, "getCookie") { args in CookieJar.cookieString(for: str(args, 0) ?? "") }
        define(cookie, "getKey") { args in
            CookieJar.value(of: str(args, 1) ?? "", in: CookieJar.cookieString(for: str(args, 0) ?? "")) ?? ""
        }
        define(cookie, "setCookie") { args in
            CookieJar.set(str(args, 1) ?? "", for: str(args, 0) ?? "")
            return NSNull()
        }
        define(cookie, "replaceCookie") { args in
            CookieJar.set(str(args, 1) ?? "", for: str(args, 0) ?? "")
            return NSNull()
        }
        define(cookie, "removeCookie") { args in
            CookieJar.remove(for: str(args, 0) ?? "")
            return NSNull()
        }
        return cookie
    }

    private static func makeCache(_ evaluator: JSEvaluator) -> JSValue {
        let cache = JSValue(newObjectIn: evaluator.jsContext)!
        weak var weakEvaluator = evaluator
        for name in ["get", "getFromMemory", "getFile"] {
            define(cache, name) { args in
                guard let ctx = weakEvaluator?.context, let key = str(args, 0) else { return NSNull() }
                return ctx.variables.get(key, scope: "cache") ?? NSNull()
            }
        }
        for name in ["put", "putMemory", "putFile"] {
            define(cache, name) { args in
                guard let ctx = weakEvaluator?.context, let key = str(args, 0) else { return NSNull() }
                let value = args.count > 1 ? PipelineValue.string(from: JSEvaluator.unwrap(args[1])) : ""
                ctx.variables.put(key, value, scope: "cache")
                return NSNull()
            }
        }
        for name in ["delete", "deleteMemory"] {
            define(cache, name) { args in
                guard let ctx = weakEvaluator?.context, let key = str(args, 0) else { return NSNull() }
                ctx.variables.put(key, nil, scope: "cache")
                return NSNull()
            }
        }
        return cache
    }

    // MARK: - Wrappers

    /// A list item for JS: JSON as a plain object, HTML as an element-like object (text/html/
    /// attr/select, stringifying to its HTML).
    static func wrap(_ item: RuleContent, evaluator: JSEvaluator) -> Any {
        switch item {
        case .json(let value):
            return value.foundationValue
        case .regexRow(let row):
            return row
        case .html(let elements):
            guard let element = elements.first() else { return "" }
            return wrapElement(element, evaluator: evaluator)
        }
    }

    private static func wrapElement(_ element: Element, evaluator: JSEvaluator) -> JSValue {
        let object = JSValue(newObjectIn: evaluator.jsContext)!
        weak var weakEvaluator = evaluator
        object.setObject(true, forKeyedSubscript: "__bridge" as NSString)
        define(object, "text") { _ in (try? element.text()) ?? "" }
        define(object, "ownText") { _ in element.ownText() }
        define(object, "html") { _ in (try? element.html()) ?? "" }
        define(object, "outerHtml") { _ in (try? element.outerHtml()) ?? "" }
        define(object, "toString") { _ in (try? element.outerHtml()) ?? "" }
        define(object, "attr") { args in (try? element.attr(str(args, 0) ?? "")) ?? "" }
        define(object, "absUrl") { args in (try? element.absUrl(str(args, 0) ?? "")) ?? "" }
        define(object, "tagName") { _ in element.tagName() }
        define(object, "select") { args in
            guard let evaluator = weakEvaluator, let css = str(args, 0),
                  let found = try? element.select(css) else { return [Any]() }
            return found.array().map { wrapElement($0, evaluator: evaluator) }
        }
        define(object, "children") { _ in
            guard let evaluator = weakEvaluator else { return [Any]() }
            return element.children().array().map { wrapElement($0, evaluator: evaluator) }
        }
        // More of jsoup's Element, as real sources call it.
        func wrapOptional(_ found: Element?) -> Any {
            guard let found, let evaluator = weakEvaluator else { return NSNull() }
            return wrapElement(found, evaluator: evaluator)
        }
        define(object, "selectFirst") { args in
            wrapOptional((try? element.select(str(args, 0) ?? ""))?.first())
        }
        define(object, "child") { args in
            let children = element.children().array()
            let index = Int(number(args, 0) ?? 0)
            return wrapOptional(index >= 0 && index < children.count ? children[index] : nil)
        }
        define(object, "parent") { _ in wrapOptional(element.parent()) }
        define(object, "nextElementSibling") { _ in wrapOptional(try? element.nextElementSibling()) }
        define(object, "previousElementSibling") { _ in wrapOptional(try? element.previousElementSibling()) }
        define(object, "next") { _ in wrapOptional(try? element.nextElementSibling()) }
        define(object, "prev") { _ in wrapOptional(try? element.previousElementSibling()) }
        define(object, "data") { _ in element.data() }
        define(object, "val") { _ in (try? element.val()) ?? "" }
        define(object, "id") { _ in element.id() }
        define(object, "className") { _ in (try? element.className()) ?? "" }
        define(object, "hasClass") { args in element.hasClass(str(args, 0) ?? "") }
        define(object, "hasAttr") { args in element.hasAttr(str(args, 0) ?? "") }
        define(object, "hasText") { _ in element.hasText() }
        define(object, "wholeText") { _ in element.textNodes().map { $0.getWholeText() }.joined() }
        define(object, "textNodes") { _ in element.textNodes().map { $0.text() } }
        define(object, "remove") { _ in try? element.remove(); return NSNull() }
        define(object, "getElementsByTag") { args in
            guard let evaluator = weakEvaluator, let found = try? element.getElementsByTag(str(args, 0) ?? "") else { return [Any]() }
            return found.array().map { wrapElement($0, evaluator: evaluator) }
        }
        define(object, "getElementsByClass") { args in
            guard let evaluator = weakEvaluator, let found = try? element.getElementsByClass(str(args, 0) ?? "") else { return [Any]() }
            return found.array().map { wrapElement($0, evaluator: evaluator) }
        }
        define(object, "getElementById") { args in wrapOptional(try? element.getElementById(str(args, 0) ?? "")) }
        return object
    }

    /// Legado's StrResponse/Connection.Response shape: body(), code()/statusCode(), url(),
    /// header(name), headers(); stringifies to the body.
    private static func makeResponse(_ response: RuleHTTPResponse?, evaluator: JSEvaluator?) -> Any {
        guard let evaluator else { return NSNull() }
        let object = JSValue(newObjectIn: evaluator.jsContext)!
        let body = response?.body ?? ""
        object.setObject(true, forKeyedSubscript: "__bridge" as NSString)
        define(object, "body") { _ in body }
        define(object, "toString") { _ in body }
        define(object, "code") { _ in response?.statusCode ?? 0 }
        define(object, "statusCode") { _ in response?.statusCode ?? 0 }
        define(object, "message") { _ in response == nil ? "请求失败" : "OK" }
        define(object, "url") { _ in response?.url ?? "" }
        define(object, "headers") { args in
            // headers("Location") -> that header's values as a list (OkHttp), no args -> all.
            guard let name = str(args, 0)?.lowercased() else { return response?.headers ?? [:] }
            return response?.headers.filter { $0.key.lowercased() == name }.map(\.value) ?? []
        }
        define(object, "header") { args in
            let name = (str(args, 0) ?? "").lowercased()
            return response?.headers.first { $0.key.lowercased() == name }?.value ?? ""
        }
        define(object, "cookies") { _ in
            let raw = response?.headers.first { $0.key.lowercased() == "set-cookie" }?.value ?? ""
            return CookieJar.parse(raw)
        }
        return object
    }

    private static func makeCipher(transformation: String, key: Data, iv: Data?, evaluator: JSEvaluator?) -> Any {
        guard let evaluator else { return NSNull() }
        let object = JSValue(newObjectIn: evaluator.jsContext)!
        define(object, "decrypt") { args in
            signedBytes(JSCrypto.crypt(cipherInput(args), transformation: transformation, key: key, iv: iv, encrypt: false) ?? Data())
        }
        define(object, "decryptStr") { args in
            decodeText(JSCrypto.crypt(cipherInput(args), transformation: transformation, key: key, iv: iv, encrypt: false) ?? Data(), charset: nil)
        }
        define(object, "encrypt") { args in
            signedBytes(JSCrypto.crypt(bytes(args, 0), transformation: transformation, key: key, iv: iv, encrypt: true) ?? Data())
        }
        define(object, "encryptBase64") { args in
            JSCrypto.crypt(bytes(args, 0), transformation: transformation, key: key, iv: iv, encrypt: true)?.base64EncodedString() ?? ""
        }
        define(object, "encryptHex") { args in
            hex(JSCrypto.crypt(bytes(args, 0), transformation: transformation, key: key, iv: iv, encrypt: true))
        }
        return object
    }

    /// `(data, key, transformation, iv)` -- Legado's argument order for the aes*/des* helpers.
    private static func cipherArgs(_ args: [JSValue], defaultAlgorithm: String) -> (String, Data, Data?) {
        let transformation = str(args, 2) ?? "\(defaultAlgorithm)/ECB/PKCS5Padding"
        return (transformation, bytes(args, 1), args.count > 3 ? bytes(args, 3) : nil)
    }

    /// `(data, key, mode, padding, iv)` -> a Java transformation string.
    private static func separateCipherArgs(_ args: [JSValue], algorithm: String) -> (String, Data, Data?) {
        let mode = str(args, 2) ?? "ECB"
        let padding = str(args, 3) ?? "PKCS5Padding"
        return ("\(algorithm)/\(mode)/\(padding)", bytes(args, 1), args.count > 4 ? bytes(args, 4) : nil)
    }

    private static func decryptString(_ args: [JSValue], defaultAlgorithm: String) -> String {
        let (transformation, key, iv) = cipherArgs(args, defaultAlgorithm: defaultAlgorithm)
        let input = textToCipherBytes(str(args, 0) ?? "")
        return decodeText(JSCrypto.crypt(input, transformation: transformation, key: key, iv: iv, encrypt: false) ?? Data(), charset: nil)
    }

    /// Cipher input given as bytes, or as text that is hex (Hutool checks hex first) or Base64.
    private static func cipherInput(_ args: [JSValue]) -> Data {
        guard let first = args.first else { return Data() }
        if first.isArray { return bytes(args, 0) }
        return textToCipherBytes(first.toString())
    }

    private static func textToCipherBytes(_ text: String) -> Data {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed.count % 2 == 0, trimmed.allSatisfy(\.isHexDigit) { return hexData(trimmed) }
        return base64Data(trimmed) ?? Data(trimmed.utf8)
    }

    // MARK: - HTTP

    /// `url` may carry Legado options (`url,{"method":"POST","body":...,"headers":{...}}`).
    private static func request(_ url: String, context: RuleEvaluationContext) -> RuleHTTPResponse? {
        let parsed = RuleURLOptions.parse(url)
        return fetch(parsed.url, method: parsed.method, headers: parsed.headers, body: parsed.body, context: context)
    }

    private static func fetch(
        _ url: String, method: String, headers: [String: String], body: String?, context: RuleEvaluationContext
    ) -> RuleHTTPResponse? {
        guard let fetchSync = context.fetchSync else {
            context.log("JS 网络请求不可用: \(url)")
            return nil
        }
        var merged = context.source?.parsedHeaders() ?? [:]
        headers.forEach { merged[$0.key] = $0.value }
        let absolute = URLResolver.resolve(url, against: context.baseURL)
        return fetchSync(RuleHTTPRequest(url: absolute, method: method.uppercased(), headers: merged, body: body))
    }

    // MARK: - Argument helpers

    static func define(_ object: JSValue, _ name: String, _ body: @escaping ([JSValue]) -> Any) {
        let block: Block = {
            let args = (JSContext.currentArguments() as? [JSValue]) ?? []
            return body(args)
        }
        object.setObject(block, forKeyedSubscript: name as NSString)
    }

    private static func currentContent(_ ctx: RuleEvaluationContext) -> RuleContent {
        if let content = ctx.currentContent { return content }
        return (try? RuleContent.parse(body: ctx.rawBody ?? "", baseURL: ctx.baseURL)) ?? .regexRow([])
    }

    private static func str(_ args: [JSValue], _ index: Int) -> String? {
        guard index < args.count, !args[index].isUndefined, !args[index].isNull else { return nil }
        return args[index].toString()
    }

    private static func bool(_ args: [JSValue], _ index: Int) -> Bool {
        guard index < args.count, !args[index].isUndefined, !args[index].isNull else { return false }
        return args[index].toBool()
    }

    private static func number(_ args: [JSValue], _ index: Int) -> Double? {
        guard index < args.count, !args[index].isUndefined, !args[index].isNull else { return nil }
        let value = args[index]
        if value.isNumber { return value.toDouble() }
        return Double(value.toString().trimmingCharacters(in: .whitespaces))
    }

    /// A string (UTF-8 bytes) or a JS array of (possibly signed) byte values.
    private static func bytes(_ args: [JSValue], _ index: Int) -> Data {
        guard index < args.count, !args[index].isUndefined, !args[index].isNull else { return Data() }
        let value = args[index]
        if value.isArray, let array = value.toArray() {
            return Data(array.map { UInt8(truncatingIfNeeded: ($0 as? NSNumber)?.intValue ?? 0) })
        }
        return Data(value.toString().utf8)
    }

    private static func stringMap(_ value: JSValue) -> [String: String] {
        if value.isString { return jsonStringMap(value.toString()) ?? [:] }
        guard let dict = value.toDictionary() else { return [:] }
        var result: [String: String] = [:]
        for (key, item) in dict { result["\(key)"] = PipelineValue.string(from: item) }
        return result
    }

    static func jsonStringMap(_ text: String) -> [String: String]? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object.mapValues { PipelineValue.string(from: $0) }
    }

    private static func signedBytes(_ data: Data) -> [Int] {
        data.map { Int(Int8(bitPattern: $0)) }
    }

    private static func hex(_ data: Data?) -> String {
        (data ?? Data()).map { String(format: "%02x", $0) }.joined()
    }

    private static func hexData(_ text: String) -> Data {
        var data = Data()
        var index = text.startIndex
        while index < text.endIndex, let next = text.index(index, offsetBy: 2, limitedBy: text.endIndex) {
            if let byte = UInt8(text[index..<next], radix: 16) { data.append(byte) }
            index = next
        }
        return data
    }

    private static func base64Data(_ text: String) -> Data? {
        var normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: "\n", with: "").replacingOccurrences(of: "\r", with: "")
        while normalized.count % 4 != 0 { normalized += "=" }
        return Data(base64Encoded: normalized)
    }

    private static func decodeText(_ data: Data, charset: String?) -> String {
        if let kind = LegacyTextEncoding.kind(forCharset: charset), let text = LegacyTextEncoding.decode(data, as: kind) {
            return text
        }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    /// Java's `URLEncoder.encode`: unreserved `A-Za-z0-9.-*_`, space as `+`.
    private static func formEncode(_ text: String, charset: String?) -> String {
        LegacyTextEncoding.percentEncode(text, charset: charset)
            .replacingOccurrences(of: "%20", with: "+")
            .replacingOccurrences(of: "~", with: "%7E")
            .replacingOccurrences(of: "%2A", with: "*")
    }

    private static func format(_ date: Date, pattern: String, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

/// Cookies shared with the app's URLSession requests (HTTPCookieStorage.shared).
enum CookieJar {
    static func cookieString(for urlString: String) -> String {
        guard let url = URL(string: urlString.contains("://") ? urlString : "https://" + urlString),
              let cookies = HTTPCookieStorage.shared.cookies(for: url) else { return "" }
        return cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    static func value(of key: String, in cookie: String) -> String? {
        parse(cookie)[key]
    }

    static func parse(_ cookie: String) -> [String: String] {
        var result: [String: String] = [:]
        for pair in cookie.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, !parts[0].isEmpty { result[parts[0]] = parts[1] }
        }
        return result
    }

    static func set(_ cookie: String, for urlString: String) {
        guard let url = URL(string: urlString.contains("://") ? urlString : "https://" + urlString), let host = url.host else { return }
        for (name, value) in parse(cookie) {
            if let item = HTTPCookie(properties: [.domain: host, .path: "/", .name: name, .value: value]) {
                HTTPCookieStorage.shared.setCookie(item)
            }
        }
    }

    static func remove(for urlString: String) {
        guard let url = URL(string: urlString.contains("://") ? urlString : "https://" + urlString),
              let cookies = HTTPCookieStorage.shared.cookies(for: url) else { return }
        cookies.forEach(HTTPCookieStorage.shared.deleteCookie)
    }
}
#endif
