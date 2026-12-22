import XCTest

/// Which recognizer is used for a language.
final class SpeechEngineTests: XCTestCase {
    /// What a Mac with macOS 27 and English and Arabic on it said.
    private var modern: SpeechSupport {
        func locales(_ identifiers: String) -> [Locale] { identifiers.split(separator: " ").map { Locale(identifier: String($0)) } }
        return SpeechSupport(
            transcriber: .init(known: locales("de_AT de_CH de_DE en_AU en_CA en_GB en_IE en_IN en_NZ en_SG en_US en_ZA es_CL es_ES es_MX es_US fr_BE fr_CA fr_CH fr_FR"
                                              + " hi_IN it_IT ja_JP ko_KR pt_BR pt_PT yue_CN zh_CN zh_HK zh_TW"),
                               installed: locales("en_AU en_CA en_GB en_IE en_IN en_NZ en_SG en_US en_ZA")),
            dictation: .init(known: locales("ar_SA de_DE en_US es_ES fr_FR he_IL nb_NO pt_BR pt_PT zh_CN zh_HK zh_TW"), installed: locales("ar_SA en_US")),
            classic: locales("wuu-CN"))
    }

    private func engines(_ language: String, _ support: SpeechSupport? = nil) -> [String] {
        (support ?? modern).engines(for: Locale(identifier: language)).map { "\($0.kind) \($0.locale.identifier)" + ($0.needsModel ? " after a download" : "") }
    }

    func testBeforeMacOS26TheOlderRecognizerIsAskedForWhatWasWanted() {
        XCTAssertEqual(engines("en_EG", SpeechSupport()), ["classic en_EG"])
        XCTAssertEqual(engines("ar-EG", SpeechSupport(classic: [Locale(identifier: "ar-SA")])), ["classic ar-EG"])
    }

    func testBestRecognizerComesFirst() {
        XCTAssertEqual(engines("en_US"), ["transcriber en_US", "dictation en_US", "classic en_US"])
        XCTAssertEqual(engines("fr_CA"), ["transcriber fr_CA after a download", "dictation fr_FR after a download", "classic fr_CA"])
        // Only dictation knows Arabic, and only the older one Shanghainese.
        XCTAssertEqual(engines("ar_EG"), ["dictation ar_SA", "classic ar_EG"])
        XCTAssertEqual(engines("wuu_CN"), ["classic wuu_CN"])
        XCTAssertEqual(engines("fa_IR"), ["classic fa_IR"])
    }

    func testRegionWithoutAVariantOfItsOwnGetsTheClosest() {
        func first(_ language: String) -> String { engines(language)[0] }
        XCTAssertEqual(first("en_EG"), "transcriber en_US")
        XCTAssertEqual(first("en"), "transcriber en_US")
        XCTAssertEqual(first("de_LU"), "transcriber de_DE after a download")
        XCTAssertEqual(first("es_AR"), "transcriber es_MX after a download")
        XCTAssertEqual(first("es-419"), "transcriber es_MX after a download")
        XCTAssertEqual(first("es_GQ"), "transcriber es_ES after a download")
        XCTAssertEqual(first("pt_AO"), "transcriber pt_PT after a download")
        XCTAssertEqual(first("pt"), "transcriber pt_BR after a download")
        XCTAssertEqual(first("no_NO"), "dictation nb_NO after a download")
        XCTAssertEqual(first("zh-Hant_US"), "transcriber zh_TW after a download")
        XCTAssertEqual(first("zh-Hans_EG"), "transcriber zh_CN after a download")
        XCTAssertEqual(first("yue_HK"), "transcriber zh_HK after a download")
        XCTAssertEqual(first("yue_CN"), "transcriber yue_CN after a download")
    }

    func testVariantThatIsHereSavesADownload() {
        var support = modern
        support.transcriber.installed = [Locale(identifier: "de-CH"), Locale(identifier: "en-GB")]
        XCTAssertEqual(engines("de_LU", support)[0], "transcriber de_CH")
        XCTAssertEqual(engines("en_EG", support)[0], "transcriber en_GB")
        // But it isn't what someone from the United States speaks.
        XCTAssertEqual(engines("en_US", support)[0], "transcriber en_US after a download")
    }

    func testListOfLanguages() {
        let all = modern.all.map(\.identifier)
        XCTAssertEqual(Set(all).count, all.count)
        XCTAssertEqual(all.filter { $0.hasPrefix("en") }.count, 9)
        XCTAssertTrue(all.contains("ar_SA") && all.contains("nb_NO") && all.contains("wuu-CN"))
        // The older recognizer is no way to more Englishes.
        var support = modern
        support.classic.append(Locale(identifier: "en-PH"))
        XCTAssertEqual(support.all.map(\.identifier), all)
        XCTAssertEqual(SpeechSupport(classic: [Locale(identifier: "en-US")]).all.map(\.identifier), ["en-US"])
    }

    func testSameLanguageHoweverItIsWritten() {
        XCTAssertTrue(SpeechSupport.isSame(Locale(identifier: "en_US"), Locale(identifier: "en-US")))
        XCTAssertFalse(SpeechSupport.isSame(Locale(identifier: "en_US"), Locale(identifier: "en_GB")))
    }
}
