//
//  TextEncodingGuess.swift
//  LocalMind
//
//  Which encoding a text is in that isn't UTF-8 and doesn't say. A bank's CSV
//  from Bulgaria, subtitles in Polish and an old text in Japanese were all
//  read as Western European: "Äàòà" for "Дата", and no question found them.
//  Each encoding is tried, and the letters that come out looked at: only in
//  the right one are they a language's common letters, in its order of cases.
//

import Foundation

nonisolated enum TextEncodingGuess {
    /// The encoding by its internet name, or nil for the usual Western one.
    /// `encoding` finds the system's for a name.
    static func name(for data: Data, encoding: (String) -> String.Encoding?) -> String? {
        let sample = sample(of: data)
        guard !sample.isEmpty else { return nil }
        var best: (name: String, score: Double)?
        var western: Double = 0
        for name in names {
            guard let encoding = encoding(name), let text = String(data: sample, encoding: encoding), !text.contains("\u{FFFD}"),
                  !text.unicodeScalars.contains(where: { (0x80...0x9F).contains($0.value) }) else { continue }
            let score = score(of: text, in: name)
            if name == names[0] { western = score }
            if score > best?.score ?? 0 { best = (name, score) }
        }
        guard let best, best.name != names[0], best.score >= 0.5, best.score > western else { return nil }
        return best.name
    }

    /// The lines that aren't all ASCII, up to a few pages of them.
    private static func sample(of data: Data) -> Data {
        var sample = Data()
        for line in data.prefix(4_000_000).split(separator: UInt8(ascii: "\n")) where line.contains(where: { $0 >= 0x80 }) {
            if line.count <= 4_000 {
                sample.append(line)
            } else {
                // Not cut within a letter of two bytes.
                let end = line.prefix(4_000).lastIndex { $0 < 0x30 }
                sample.append(end.map { line[line.startIndex..<$0] } ?? line)
            }
            sample.append(UInt8(ascii: "\n"))
            if sample.count > 12_000 { break }
        }
        return sample
    }

    /// In order of preference where two fit as well. The first is Western.
    private static let names = [
        "windows-1252", "windows-1250", "windows-1254", "windows-1257", "windows-1251", "koi8-r", "cp866", "windows-1253", "windows-1255",
        "windows-1256", "windows-874", "shift_jis", "euc-jp", "gb18030", "big5", "euc-kr",
    ]

    private static let punctuation = Set("«»–—“”‘’„‚…°€§\u{A0}·•©®™´`×№¿¡")

    /// The share of a text's own letters that are common ones, less what no
    /// language does.
    private static func score(of text: String, in name: String) -> Double {
        // One scalar each: a Thai vowel sign isn't part of its letter here.
        let characters = text.unicodeScalars.map { Character($0) }
        let letters = characters.filter { !$0.isASCII && !punctuation.contains($0) }
        guard !letters.isEmpty else { return 0 }
        let count = Double(letters.count)

        if let languages = latin[name] {
            let lower = letters.map { Character($0.lowercased()) }
            let known = languages.map { language in lower.count { language.contains($0) } }.max() ?? 0
            return (Double(known) - Double(oddities(in: characters, isWestern: name == names[0]))) / count
        }
        if name == "shift_jis" || name == "euc-jp" {
            let kana = letters.count { "\u{3041}"..."\u{3096}" ~= $0 || "\u{30A1}"..."\u{30FE}" ~= $0 }
            let halfWidth = letters.count { "\u{FF61}"..."\u{FF9F}" ~= $0 }
            return min(1, Double(kana) / count * 2) - Double(halfWidth) / count * 2
        }
        if let common = eastern[name] {
            return min(1, Double(letters.count { common.contains($0) }) / count * 1.3)
        }
        guard let common = scripts[name] else { return 0 }
        let good = letters.reduce(0.0) { $0 + (common[$1] ?? 0) }
        var bad = 0
        var upper = 0, lower = 0
        for (index, character) in characters.enumerated() {
            let next = index + 1 < characters.count ? characters[index + 1] : " "
            // "Bдcker" is no word.
            if character.isLetter, next.isLetter, character.isASCII != next.isASCII { bad += 1 }
            guard !character.isASCII, !punctuation.contains(character) else { continue }
            if !character.isLetter, !["windows-1256", "windows-874"].contains(name) { bad += 1 }
            if character.isLetter, !next.isASCII { if next.isUppercase { upper += 1 } else if next.isLowercase { lower += 1 } }
        }
        // Words that are small first and then big: koi8 read as windows-1251.
        if upper > lower { bad += upper }
        return (good - Double(bad)) / count
    }

    /// What isn't found in words in the Latin alphabet.
    private static func oddities(in characters: [Character], isWestern: Bool) -> Int {
        var odd = 0
        var run = 0
        let isSpanishOrSo = characters.contains { "áéíóú".contains($0) }
        for (index, character) in characters.enumerated() {
            let isOwn = !character.isASCII && character.isLetter
            run = isOwn ? run + 1 : 0
            // Three accents in a row, and then each more.
            if run == 3 { odd += 3 } else if run > 3 { odd += 1 }
            let before = index > 0 ? characters[index - 1] : " "
            let next = index + 1 < characters.count ? characters[index + 1] : " "
            if isOwn, character.isUppercase, before.isLowercase { odd += 1 }
            guard isWestern, isOwn else { continue }
            switch Character(character.lowercased()) {
            // Only begins words, in Icelandic. Turkish has its ş there.
            case "þ": if before.isLetter { odd += 1 }
            // "caffè", "crème", but no "èa": Czech and Croatian have their č there.
            case "è": if "aeiou".contains(Character(next.lowercased())) { odd += 1 }
            // End words, in Italian.
            case "ì", "ù": if next.isLetter { odd += 1 }
            // "põe". Hungarian has its ő there.
            case "õ": if isSpanishOrSo, next != "e", next != "E" { odd += 1 }
            default: break
            }
        }
        return odd
    }

    // MARK: - Letters

    /// The accented letters of the languages an encoding was made for.
    private static let latin: [String: [Set<Character>]] = [
        "windows-1252": [Set("äöüß"), Set("àâçéèêëîïôùûœ"), Set("áéíñóúü¿¡ªº"), Set("àáâãçéêíóôõúüºª"), Set("àèéìòùî"), Set("åäöé"), Set("æøåé"), Set("éëïöüáóè"), Set("áéíóúýþæðö"), Set("çëé"), Set("ê"), Set("áàéèíóòúüçï·")],
        "windows-1250": [Set("ąćęłńóśźż"), Set("áčďéěíňóřšťúůýž"), Set("áäčďéíĺľňóôŕšťúýž"), Set("áéíóöőúüű"), Set("ăâîşţșț"), Set("čćđšž")],
        "windows-1254": [Set("çğıöşüâî")],
        "windows-1257": [Set("ąčęėįšųūž"), Set("āčēģīķļņšūž"), Set("äöõüšž")],
    ]

    /// The commonest letters first: the first ten count in full.
    private static let scripts: [String: [Character: Double]] = {
        let cyrillic = "оеаинтрсвлкмдпуяыьъзбгчйх"
        return [
            "windows-1251": cyrillic + "жіїє", "koi8-r": cyrillic + "ж", "cp866": cyrillic + "ж",
            "windows-1253": "αοιετνσηυρκπλμςάέίόύήώγδ",
            "windows-1255": "יוהלאתרשמנבדחעקפםן",
            "windows-1256": "اليمنروتبةدعسقفكأ",
            "windows-874": "านรอกเงมยลวดทสตะปบคห่้ีิัแใ็",
        ].mapValues { letters in
            Dictionary(letters.unicodeScalars.enumerated().map { (Character($0.element), $0.offset < 10 ? 1 : 0.7) }) { first, _ in first }
        }
    }()

    private static let eastern: [String: Set<Character>] = [
        "gb18030": Set(
            "的一是不了在人有我他这中大来上国个到说们为子和你地出道也时年得就那要下以生会自着去之过家学对可她里后小么心多天而能好都然没日于起还发成事只作当想看文无开手十用主行方又如前所本见经头面公同三已老从动两长"
            + "知民样现分将外但身些与高意进把法此实回二理美点月明其种声全工己话儿者向情部正名定女问力机给等几很业最间新什打便位因重被走电四第门相次东政海口使教西再平真听世气信北少关并内加化由却代军产入先山五太水万市"
            + "眼体别处总才场师书比住员九笑性通目华报立马命张活难神数件安表原车白应路期叫死常提感金何更反合放做系计或司利受光王果亲界及今京务制解各任至清物台象记边共风战干接它许八特觉望直服毛林题建南度统色字请交爱让"
            + "认算论百吃义科怎元社术结六功指思非流每青管夫连远资队跟带花快条院变联言权往展该领传近留红治决周保达办运武半候七必城父强步完革深区即求品士转量空甚众技轻程告江语英基派满式李息写呢识极令黄德收脸钱党倒未持"
            + "取设始版双历越史商千片容研像找友孩站广改议形委早房音火际则首单据导影失拿网香似斯专石若兵弟谁校读志飞观争究包组造落视济喜离虽坏"
        ),
        "big5": Set(
            "的一是不了在人有我他這中大來上國個到說們為子和你地出道也時年得就那要下以生會自著去之過家學對可她里後小麼心多天而能好都然沒日於起還發成事只作當想看文無開手十用主行方又如前所本見經頭面公同三已老從動兩長"
            + "知民樣現分將外但身些與高意進把法此實回二理美點月明其種聲全工己話兒者向情部正名定女問力機給等幾很業最間新什打便位因重被走電四第門相次東政海口使教西再平真聽世氣信北少關並內加化由卻代軍產入先山五太水萬市"
            + "眼體別處總才場師書比住員九笑性通目華報立馬命張活難神數件安表原車白應路期叫死常提感金何更反合放做系計或司利受光王果親界及今京務制解各任至清物台象記邊共風戰干接它許八特覺望直服毛林題建南度統色字請交愛讓"
            + "認算論百吃義科怎元社術結六功指思非流每青管夫連遠資隊跟帶花快條院變聯言權往展該領傳近留紅治決周保達辦運武半候七必城父強步完革深區即求品士轉量空甚眾技輕程告江語英基派滿式李息寫呢識極令黃德收臉錢黨倒未持"
            + "取設始版雙歷越史商千片容研像找友孩站廣改議形委早房音火際則首單據導影失拿網香似斯專石若兵弟誰校讀志飛觀爭究包組造落視濟喜離雖壞"
        ),
        "euc-kr": Set(
            "이다는의에을하가고지를은사로한기도리자시인어대일서있나라아그정해수과제보전만부장것주게여모안들연없및등원면으할세무구상"
        ),
    ]
}
