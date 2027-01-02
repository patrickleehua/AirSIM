import XCTest

/// Drives the installed, unmodified AirSIM app against ../run.sh --lan --control.
/// Each step is reported on its own, so one stuck screen does not hide the rest.
final class BenchUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private lazy var app = XCUIApplication(bundleIdentifier: env["BENCH_APP"] ?? "com.example.airsim")
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var shot = 0

    private func bench(_ command: String) -> String {
        var url = URLComponents(string: "http://127.0.0.1:\(env["BENCH_CONTROL"] ?? "")/")!
        url.queryItems = [URLQueryItem(name: "do", value: command)]
        var request = URLRequest(url: url.url!)
        request.httpMethod = "POST"
        request.setValue("1", forHTTPHeaderField: "X-Bench")
        var text = ""
        let done = expectation(description: command)
        URLSession.shared.dataTask(with: request) { data, _, _ in
            text = String(decoding: data ?? Data(), as: UTF8.self); done.fulfill()
        }.resume()
        wait(for: [done], timeout: 30)
        return text
    }

    private func picture(_ name: String) {
        shot += 1
        guard let folder = env["BENCH_SHOTS"] else { return }
        let file = String(format: "%@/%02d-%@.png", folder, shot, name)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: file))
    }

    /// Answers permission questions, which belong to SpringBoard, and closes the
    /// app's own "new version" sheet, which can arrive at any time.
    private func allowAlerts() {
        let seen = app.buttons["知道了"]
        if seen.exists, seen.isHittable { seen.tap() }
        for title in ["Allow", "允许", "OK", "好", "Allow While Using App"] {
            let button = springboard.alerts.buttons[title]
            if button.exists { button.tap() }
        }
    }

    private func appears(_ element: XCUIElement, _ seconds: TimeInterval = 10) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            allowAlerts()
            if element.exists { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        } while Date() < end
        return false
    }

    private func benchReports(_ text: String, _ seconds: TimeInterval = 10) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if bench("i").contains(text) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        } while Date() < end
        return false
    }

    @discardableResult private func step(_ name: String, _ body: () -> String?) -> Bool {
        let problem = body()
        print("BENCH-UI \(problem == nil ? "PASS" : "FAIL") \(name)\(problem.map { ": " + $0 } ?? "")")
        if problem != nil {
            print("BENCH-UI screen: \(app.staticTexts.allElementsBoundByIndex.prefix(30).map(\.label))")
            picture("failed")
        }
        return problem == nil
    }

    private func text(_ part: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func tab(_ title: String) {
        allowAlerts()
        let button = app.tabBars.buttons[title].firstMatch
        // Since v0.9.13 the settings have a tab bar of their own.
        let home = app.tabBars.buttons["首页"].firstMatch
        if !button.exists, home.exists, home.isHittable { home.tap(); _ = button.waitForExistence(timeout: 5) }
        if button.exists, button.isHittable { button.tap() }
    }

    func testBench() {
        executionTimeAllowance = 600
        continueAfterFailure = true
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.activate() // run.sh started it, to keep its debug output
        let notes = app.buttons.matching(NSPredicate(format: "label IN %@", ["开始使用", "确定并关闭新功能介绍"])).firstMatch
        if appears(notes, 15) { notes.tap() }
        let later = app.buttons["稍后在设置中配对"]
        if appears(later, 5) { later.tap() }
        _ = appears(app.buttons["知道了"], 15) // the update check finishes late
        _ = appears(app.tabBars.firstMatch)
        picture("start")

        // A simulator ends every CallKit call at once, and the app then deadlocks
        // (callkit-main-thread.sh). Its "VoWLAN" mode dials without CallKit.
        if env["BENCH_CALLKIT"] != "1" {
            step("choose VoWLAN mode") {
                tab("设置")
                for row in ["settings.link.connections", "settings.link.mode", "settings.mode.vowlan"] {
                    guard appears(app.buttons[row]) else { return "no row \(row)" }
                    app.buttons[row].tap()
                }
                let chosen = app.buttons["settings.mode.vowlan"].isSelected
                for _ in 0..<2 { app.navigationBars.buttons.firstMatch.tap() }
                return chosen ? nil : "the mode was not selected"
            }
        }
        let paired = step("manual IP pairing") {
            tab("设置")
            guard appears(app.buttons["settings.link.add"]) else { return "no add-device row" }
            app.buttons["settings.link.add"].tap()
            guard appears(app.buttons["settings.link.pairManual"]) else { return "no manual pairing row" }
            app.buttons["settings.link.pairManual"].tap()
            // Without a Relay the app refuses to pair until this is on.
            let cloud = app.staticTexts["本次配对的云端通知"].firstMatch
            guard appears(cloud) else { return "no cloud notification section" }
            cloud.tap()
            let local = app.switches["localPairingOnly"].firstMatch
            guard appears(local, 5) else { return "no local-only switch" }
            if local.value as? String != "1" {
                local.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            }
            guard local.value as? String == "1" else { return "the local-only switch stayed off" }
            let host = app.textFields["manualPairingHost"]
            guard appears(host) else { return "no address field" }
            host.tap(); host.typeText(env["BENCH_HOST"] ?? "")
            let port = app.textFields["manualPairingPort"]
            port.tap(); port.typeText("8580")
            let code = app.textFields["安卓显示的 6 位验证码"]
            guard appears(code, 3) else { return "no code field" }
            code.tap(); code.typeText(String(bench("p").suffix(6)))
            picture("pairing")
            let connect = app.buttons["连接并加密配对"]
            if !connect.isHittable { app.swipeUp() }
            connect.tap()
            app.swipeDown(); app.swipeDown() // the result is above the form
            let saved = appears(text("已保存"), 20)
            picture("paired")
            return saved ? nil : "the app did not confirm the pairing; bench: \(bench("i"))"
        }
        guard paired else { return } // nothing below can work
        step("online state") {
            let online = appears(text("已验证在线"), 20)
            tab("拨号")
            let card = appears(text("AirSIM MU300"), 15)
            _ = appears(app.buttons["dial-pad-sim-slot"], 15)
            picture("online")
            return online && card ? nil : "verified online: \(online), device card: \(card)"
        }
        step("outgoing call") {
            tab("拨号")
            guard appears(app.buttons["2 ABC"]) else { return "no dial pad" }
            app.buttons["0 +"].press(forDuration: 0.8) // "+"
            for digit in "12025550123" {
                app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", String(digit), "\(digit) ")).firstMatch.tap()
            }
            guard let call = app.buttons.allElementsBoundByIndex.first(where: {
                ["phone.fill", "通话"].contains($0.label) && $0.isHittable
            }) else { return "no call button: \(app.buttons.allElementsBoundByIndex.map(\.label))" }
            guard call.isEnabled else { return "the call button is disabled" }
            call.tap()
            guard benchReports("通话：对方响铃", 15) || benchReports("通话：正在拨出", 1) else { return "the dial did not reach the modem" }
            picture("dialing")
            _ = bench("a")
            guard appears(app.buttons["静音"], 15) else { return "the call screen never showed the answered call" }
            return nil
        }
        if env["BENCH_MIC"] != "1" {
            RunLoop.current.run(until: Date().addingTimeInterval(5))
            picture("in-call")
            print("BENCH-UI SKIP audio during the call: the simulator has no microphone permission")
        } else { step("audio during the call") {
            RunLoop.current.run(until: Date().addingTimeInterval(8))
            picture("in-call")
            let state = bench("i")
            print("BENCH-UI audio: \(state.components(separatedBy: "\n").prefix(3))")
            return state.contains("音频会话：是") ? nil : "no PCM session"
        } }
        step("hang up from the app") { hangUp() }
        step("incoming call, answer") {
            _ = bench("c")
            let answer = app.buttons["接听"]
            let shown = appears(answer, 15)
            picture("incoming")
            guard shown else { return "no answer button in the app" }
            answer.tap()
            return benchReports("接听 1", 10) ? nil : "the answer did not reach the modem"
        }
        if bench("i").contains("通话：通话中"), appears(app.buttons["挂断"], 3) {
            step("hang up the answered call") { hangUp() }
        } else {
            // callservicesd: "Disconnecting call because there wont be a UI to host the call"
            print("BENCH-UI SKIP hang up the answered call: the simulator's CallKit had already ended it")
        }
        _ = bench("h")
        step("incoming call, remote side hangs up") {
            _ = benchReports("通话：空闲")
            RunLoop.current.run(until: Date().addingTimeInterval(3))
            _ = bench("c")
            guard appears(app.buttons["接听"], 15) else { return "no answer button in the app" }
            _ = bench("h")
            let end = Date().addingTimeInterval(15)
            while app.buttons["接听"].exists, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.5)) }
            return app.buttons["接听"].exists ? "the call screen stayed open" : nil
        }
        step("SMS in") {
            _ = bench("s 模拟短信 2468")
            tab("短信")
            let arrived = appears(text("2468"), 25)
            picture("sms-list")
            return arrived ? nil : "the message is not listed"
        }
        step("SMS out") {
            text("2468").tap()
            let reply = app.descendants(matching: .any)["sms.reply"].firstMatch
            guard appears(reply) else { return "no reply field" }
            reply.tap(); reply.typeText("bench reply")
            let send = app.buttons["发送"]
            guard appears(send, 5) else { return "no send button" }
            send.tap()
            let sent = benchReports("发短信 1", 20)
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            picture("sms-thread")
            return sent ? nil : "the message did not reach the modem"
        }
        step("call history") {
            app.terminate(); app.launch()
            guard appears(app.tabBars.firstMatch, 15) else { return "the app did not restart" }
            tab("最近")
            RunLoop.current.run(until: Date().addingTimeInterval(3))
            picture("recents")
            tab("拨号")
            let online = appears(app.buttons["dial-pad-sim-slot"], 20)
            picture("online-after-restart")
            return online ? nil : "the device is not back online after restarting the app"
        }
    }

    private func hangUp() -> String? {
        let button = app.buttons["挂断"]
        guard appears(button, 5) else { return "no hang-up button" }
        button.tap()
        guard benchReports("通话：空闲", 10) else { return "the modem still has a call" }
        return benchReports("音频会话：否", 12) ? nil : "the audio session stayed open"
    }
}
