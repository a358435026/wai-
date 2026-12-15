import XCTest

final class TongchuanUITests: XCTestCase {
    override func setUp() { super.setUp(); continueAfterFailure = false }
    private func waitReady(_ element: XCUIElement) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true AND hittable == true"), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 12), .completed, element.debugDescription)
    }
    private func openLanguages(_ app: XCUIApplication) {
        openMore(app, destination: "语言与输出")
        app.buttons["语言与输出"].tap()
        XCTAssertTrue(app.buttons["targetLanguagePicker"].waitForExistence(timeout: 5))
    }
    private func openMore(_ app: XCUIApplication, destination: String) {
        app.buttons["moreOptions"].tap()
        if !app.buttons[destination].waitForExistence(timeout: 5) {
            app.buttons["moreOptions"].tap()
        }
        XCTAssertTrue(app.buttons[destination].waitForExistence(timeout: 5))
    }
    func testNativeHomeProviderAndQuickDirectionSwap() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-reset-languages", "--ui-captions"]
        app.launch()
        XCTAssertTrue(app.buttons["currentProvider"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["currentProvider"].label.contains("火山引擎"))
        let swap = app.buttons["quickSwapLanguages"]
        XCTAssertTrue(swap.isEnabled)
        swap.tap()
        XCTAssertTrue(app.buttons["scenePicker"].label.contains("中文"))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Native home country flags and quick direction swap"
        shot.lifetime = .keepAlways; add(shot)
    }
    func testHomeLanguageSelectorsSearchEnglishNamesAndFilterOutput() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-reset-languages"]
        app.launch()
        let source = app.buttons["homeSourceLanguage"]
        waitReady(source)
        source.tap()
        let sourceSearch = app.searchFields.firstMatch
        waitReady(sourceSearch)
        sourceSearch.tap()
        sourceSearch.typeText("English")
        let english = app.buttons["language-en"]
        waitReady(english)
        english.tap()
        waitReady(source)
        XCTAssertTrue(source.label.contains("英语"))

        let target = app.buttons["scenePicker"]
        waitReady(target)
        target.tap()
        let captionsOnly = app.segmentedControls.buttons["仅字幕"]
        waitReady(captionsOnly)
        captionsOnly.tap()
        let targetSearch = app.searchFields.firstMatch
        targetSearch.tap()
        targetSearch.typeText("Hindi")
        let hindi = app.buttons["language-hi"]
        waitReady(hindi)
        hindi.tap()
        waitReady(target)
        XCTAssertTrue(target.label.contains("印地语"))
        XCTAssertTrue(app.staticTexts["outputModeHint"].waitForExistence(timeout: 5))
    }
    private func selectLanguage(_ code: String, named name: String, from picker: XCUIElement, in app: XCUIApplication) {
        waitReady(picker)
        picker.tap()
        let search = app.searchFields.firstMatch
        waitReady(search)
        search.tap()
        search.typeText(name)
        let language = app.buttons["language-\(code)"]
        waitReady(language)
        language.tap()
    }
    func testSelectingArabicDefaultsToTwoWayVolcengineAndAllowsChangingPartner() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-reset-languages"]
        app.launch()
        let target = app.buttons["scenePicker"]
        selectLanguage("ar", named: "Arabic", from: target, in: app)
        let hint = app.staticTexts["pairedConversationHint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        XCTAssertTrue(hint.label.contains("阿拉伯语时译成中文"))
        XCTAssertTrue(hint.label.contains("中文时译成阿拉伯语"))
        XCTAssertEqual(target.label, "中文 ↔ 阿拉伯语")
        XCTAssertFalse(app.buttons["volcengineTurnDirection"].exists)
        XCTAssertFalse(app.buttons["quickSwapLanguages"].exists)
        XCTAssertTrue(app.buttons["currentProvider"].label.contains("火山引擎"))
        let modes = app.buttons["conversationMode"]
        XCTAssertTrue(modes.label.contains("双向自动互译"))
        selectLanguage("es", named: "Spanish", from: target, in: app)
        waitReady(target)
        XCTAssertEqual(target.label, "中文 ↔ 西班牙语")
        modes.tap()
        app.buttons["固定方向"].tap()
        waitReady(app.buttons["volcengineTurnDirection"])
        selectLanguage("ar", named: "Arabic", from: target, in: app)
        waitReady(app.buttons["volcengineTurnDirection"])
        XCTAssertFalse(hint.exists)
        modes.tap()
        app.buttons["中文 ↔ 阿拉伯语 · 火山"].tap()
        XCTAssertTrue(hint.waitForExistence(timeout: 5))
        XCTAssertEqual(target.label, "中文 ↔ 阿拉伯语")
        XCTAssertFalse(app.buttons["volcengineTurnDirection"].exists)
        XCTAssertEqual(app.buttons["mainAction"].label, "开始同传")
    }
    func testListenChineseSetsAutomaticInputAndMandarinOutputWithoutConnecting() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-reset-languages"]
        app.launch()
        let listen = app.buttons["listenChinese"]
        waitReady(listen)
        listen.tap()
        let settings = app.navigationBars["设置"]
        if settings.waitForExistence(timeout: 3) { settings.buttons["完成"].tap() }
        let language = app.buttons["scenePicker"]
        waitReady(language)
        XCTAssertTrue(language.label.contains("自动识别"))
        XCTAssertTrue(language.label.contains("中文"))
        XCTAssertTrue(app.buttons["currentProvider"].label.contains("阿里百炼"))
        XCTAssertTrue(app.switches["deferChineseSpeech"].exists)
        XCTAssertEqual(app.buttons["mainAction"].label, "开始同传")
        app.buttons["回到说中文"].tap()
        waitReady(listen)
        XCTAssertTrue(app.buttons["currentProvider"].label.contains("火山引擎"))
        XCTAssertTrue(language.label.contains("英语"))
    }
    func testConversationModesExposeAutomaticDirectionWithoutStartingAnotherSession() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-reset-languages"]
        app.launch()
        let modes = app.buttons["conversationMode"]
        waitReady(modes)
        modes.tap()
        let bilingual = app.buttons["中英自动互译 · 火山"]
        XCTAssertTrue(bilingual.waitForExistence(timeout: 5))
        bilingual.tap()
        let direction = app.buttons["bilingualDirection"]
        XCTAssertTrue(direction.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["mainAction"].label, "开始同传")
        selectLanguage("ar", named: "Arabic", from: direction, in: app)
        XCTAssertTrue(app.staticTexts["pairedConversationHint"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["scenePicker"].label, "中文 ↔ 阿拉伯语")
        modes.tap()
        let multilingual = app.buttons["多语自动对话 · 百炼"]
        XCTAssertTrue(multilingual.waitForExistence(timeout: 5))
        multilingual.tap()
        XCTAssertTrue(app.buttons["scenePicker"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["scenePicker"].label.contains("多语自动对话"))
        XCTAssertEqual(app.buttons["mainAction"].label, "开始同传")
    }
    func testDarkLargeTextKeepsMainActionReachable() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-reset-languages", "--ui-dark-large", "--ui-captions"]
        app.launch()
        let action = app.buttons["mainAction"]
        waitReady(action)
        XCTAssertTrue(app.buttons["moreOptions"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Dark mode accessibility text size and fixed primary action"
        shot.lifetime = .keepAlways; add(shot)
    }
    func testAutomaticFallbackAndEditableTradeTermsSettings() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-reset-languages"]
        app.launch()
        openMore(app, destination: "设置"); app.buttons["设置"].tap()
        openTradeTerms(app)
        let sample = app.buttons["sampleTerms"]
        scrollToVisible(sample, in: app)
        waitReady(sample); sample.tap()
        let save = app.buttons["saveTerms"]
        waitReady(save); save.tap()
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "已保存"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 8), .completed, app.debugDescription)
        app.navigationBars.buttons["设置"].tap()
        openTradeTerms(app)
        let editor = app.textViews["customTermsEditor"]
        if !editor.isHittable { app.swipeUp() }
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue((editor.value as? String ?? "").contains("rated power"))
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Editable trade glossary without credentials"
        shot.lifetime = .keepAlways; add(shot)
        // The live connection probe is deliberately not invoked by UI tests.
    }
    private func openTradeTerms(_ app: XCUIApplication) {
        let entry = app.buttons["tradeTerminology"]
        scrollToVisible(entry, in: app)
        entry.tap()
        XCTAssertTrue(app.navigationBars["外贸术语"].waitForExistence(timeout: 8))
    }
    private func scrollToVisible(_ element: XCUIElement, in app: XCUIApplication) {
        let top = app.navigationBars.firstMatch.frame.maxY
        let bottom = app.frame.maxY - 45
        for _ in 0..<4 {
            if element.exists && element.isHittable && element.frame.minY > top && element.frame.maxY < bottom { return }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.71, dy: 0.74))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.71, dy: 0.42)))
        }
        waitReady(element)
    }
    func testAuthenticationErrorOffersDiagnosisWithoutBlamingBalance() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-reset-languages", "--ui-auth-error"]
        app.launch()
        XCTAssertTrue(app.staticTexts["errorMessage"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["errorMessage"].label.contains("401"))
        XCTAssertTrue(app.buttons["连接诊断"].exists)
        XCTAssertFalse(app.staticTexts["下一段对话，\n从这里开始。"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot()); shot.name = "Explicit authentication failure and recovery"
        shot.lifetime = .keepAlways; add(shot)
    }
    func testProviderSetupKeepsKeysSeparateAndShowsAutomaticSource() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-reset-languages"]
        app.launch()
        openMore(app, destination: "设置"); app.buttons["设置"].tap()
        app.buttons["阿里百炼"].tap()
        let host = app.textFields["bailianHostField"]
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        host.typeText("ws-ui-test.cn-beijing.maas.aliyuncs.com")
        let key = app.secureTextFields["apiKeyField"]
        key.tap(); key.typeText("sk-ui-test-not-a-real-credential")
        let save = app.buttons["saveCredentials"]
        waitReady(save)
        save.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: key)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 10), .completed, app.debugDescription)
        XCTAssertTrue(app.buttons["scenePicker"].label.contains("自动识别"))
        openMore(app, destination: "设置"); app.buttons["设置"].tap()
        XCTAssertTrue(app.staticTexts["已保存 API Key"].waitForExistence(timeout: 5))
        app.buttons["火山引擎"].tap()
        XCTAssertTrue(app.staticTexts["尚未配置 API Key"].waitForExistence(timeout: 5))
        app.buttons["阿里百炼"].tap()
        XCTAssertTrue(app.staticTexts["已保存 API Key"].waitForExistence(timeout: 5))
        let settings = XCTAttachment(screenshot: app.screenshot())
        settings.name = "Bailian settings with isolated synthetic test credential"; settings.lifetime = .keepAlways; add(settings)
        app.buttons["完成"].tap()
        openLanguages(app)
        XCTAssertTrue(app.staticTexts["自动识别（60语种）"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["sourceLanguagePicker"].exists)
        app.buttons["targetLanguagePicker"].tap()
        let search = app.searchFields.firstMatch; search.tap(); search.typeText("hi")
        app.buttons["language-hi"].tap()
        let languages = XCTAttachment(screenshot: app.screenshot())
        languages.name = "Bailian automatic source and Hindi spoken output"; languages.lifetime = .keepAlways; add(languages)
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["scenePicker"].label.contains("印地语"))
        XCTAssertFalse(app.staticTexts["outputModeHint"].exists)
    }
    func testSearchLanguageSwapAndTrueSubtitlesMode() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-reset-languages"]
        app.launch()
        let modes = app.buttons["conversationMode"]
        waitReady(modes)
        modes.tap()
        app.buttons["固定方向"].tap()
        openLanguages(app)
        app.buttons["targetLanguagePicker"].tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap(); search.typeText("es")
        app.buttons["language-es"].tap()
        XCTAssertTrue(app.buttons["swapLanguages"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["西班牙语（墨西哥）"].waitForExistence(timeout: 5))
        app.buttons["swapLanguages"].tap()
        XCTAssertTrue(app.staticTexts["中文（普通话）"].exists)
        app.buttons["swapLanguages"].tap()
        let mode = app.switches["subtitlesOnly"]
        XCTAssertEqual(mode.value as? String, "0")
        waitReady(mode)
        let before = XCTAttachment(screenshot: app.screenshot())
        before.name = "Subtitle switch before user interaction"; before.lifetime = .keepAlways; add(before)
        mode.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: -32, dy: 0)).tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: mode)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed, app.debugDescription)
        let pair = XCTAttachment(screenshot: app.screenshot())
        pair.name = "Spanish language selection and subtitle service mode"
        pair.lifetime = .keepAlways; add(pair)
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["scenePicker"].label.contains("西班牙语"))
        XCTAssertTrue(app.staticTexts["outputModeHint"].waitForExistence(timeout: 5))
    }
    func testSpeakingVisualizationAndOfflineMicrophoneEntry() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-speaking"]
        app.launchArguments.append("--ui-reset-languages")
        app.launch()
        XCTAssertTrue(app.buttons["voiceStatus"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["正在播报 · 点击打断"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Speaking visualization (presentation fixture)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        openMore(app, destination: "连接诊断 / 测试收音")
        app.buttons["连接诊断 / 测试收音"].tap()
        XCTAssertTrue(app.buttons["localMicTest"].waitForExistence(timeout: 5))
        for _ in 0..<5 { if app.staticTexts["录音回调次数"].isHittable { break }; app.swipeUp() }
        XCTAssertTrue(app.staticTexts["录音回调次数"].exists)
    }
    func testLaunchAndCredentialSetup() throws {
        let app = XCUIApplication()
        app.launchArguments.append("--ui-reset-languages")
        app.launch()
        XCTAssertTrue(app.buttons["scenePicker"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["mainAction"].exists)
        openMore(app, destination: "设置")
        app.buttons["设置"].tap()
        XCTAssertTrue(app.secureTextFields["apiKeyField"].waitForExistence(timeout: 5))
        // No API Key or live billable request is used by this smoke test.
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Settings"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["完成"].tap()
        let home = XCTAttachment(screenshot: app.screenshot())
        home.name = "Home"
        home.lifetime = .keepAlways
        add(home)
        openLanguages(app)
        XCTAssertTrue(app.buttons["faceToFaceScene"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        openMore(app, destination: "连接诊断 / 测试收音")
        app.buttons["连接诊断 / 测试收音"].tap()
        for _ in 0..<6 { if app.staticTexts["音频已发送包数"].isHittable { break }; app.swipeUp() }
        XCTAssertTrue(app.staticTexts["音频已发送包数"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
    }
    func testCaptionDisplayCanBeHiddenWithoutStoppingSession() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-captions"]
        app.launchArguments.append("--ui-reset-languages")
        app.launch()
        XCTAssertTrue(app.staticTexts["您好，我想了解这款电动车的续航和交货时间。"].waitForExistence(timeout: 10))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        XCTAssertTrue(app.staticTexts["Hello, I would like to know the range and delivery time of this electric bike."].exists)
        XCTAssertTrue(app.buttons["voiceStatus"].exists)
        attachment.name = "Bilingual conversation"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.buttons["隐藏字幕"].tap()
        XCTAssertTrue(app.buttons["显示字幕"].exists)
        XCTAssertFalse(app.staticTexts["您好，我想了解这款电动车的续航和交货时间。"].exists)
    }
}
