//
//  TextEncodingGuessTests.swift
//  LocalMindTests
//

import XCTest
@testable import LocalMind

final class TextEncodingGuessTests: XCTestCase {
    private func assertRead(_ text: String, _ name: String, line: UInt = #line) throws {
        let encoding = try XCTUnwrap(DocumentImporter.encoding(named: name), name, line: line)
        let data = try XCTUnwrap(text.data(using: encoding), name, line: line)
        XCTAssertEqual(DocumentImporter.decodeText(data), text, name, line: line)
    }

    func testTextsOfManyLanguages() throws {
        try assertRead("Дата;Описание;Сума\n14.03.2026;Плащане в магазин;-23,40\n15.03.2026;Заплата;2100,00\n", "windows-1251")
        try assertRead("Все люди рождаются свободными и равными в своем достоинстве и правах.", "windows-1251")
        try assertRead("Все люди рождаются свободными и равными в своем достоинстве и правах.", "koi8-r")
        try assertRead("1\n00:00:01,000 --> 00:00:03,000\nNie wiem, dokąd idziesz.\nWróć, proszę, już późno. Będę czekać.\n", "windows-1250")
        try assertRead("Všichni lidé rodí se svobodní a sobě rovní co do důstojnosti a práv. Jsou nadáni rozumem a svědomím.", "windows-1250")
        try assertRead("Minden emberi lény szabadon születik és egyenlő méltósága és joga van. Az emberek, ésszel és lelkiismerettel bírván, egymással szemben testvéri szellemben kell hogy viseltessenek. Üdvözlettel, a főnök.", "windows-1250")
        try assertRead("Bütün insanlar hür, haysiyet ve haklar bakımından eşit doğarlar. Akıl ve vicdana sahiptirler.", "windows-1254")
        try assertRead("Όλοι οι άνθρωποι γεννιούνται ελεύθεροι και ίσοι στην αξιοπρέπεια και τα δικαιώματα.", "windows-1253")
        try assertRead("כל בני האדם נולדו בני חורין ושווים בערכם ובזכויותיהם. כולם חוננו בתבונה ובמצפון, לפיכך חובה עליהם לנהוג איש ברעהו ברוח של אחווה.", "windows-1255")
        try assertRead("يولد جميع الناس أحرارا متساوين في الكرامة والحقوق. وقد وهبوا عقلا وضميرا وعليهم أن يعامل بعضهم بعضا بروح الإخاء.", "windows-1256")
        try assertRead("すべての人間は、生まれながらにして自由であり、かつ、尊厳と権利とについて平等である。", "shift_jis")
        try assertRead("人人生而自由,在尊严和权利上一律平等。他们有理性和良心,并应以兄弟关系的精神相对待。", "gb18030")
        try assertRead("人人生而自由,在尊嚴和權利上一律平等。他們有理性和良心,請以手足關係的精神相對待。", "big5")
        try assertRead("모든 인간은 태어날 때부터 자유로우며 그 존엄과 권리에 있어 동등하다.", "euc-kr")
    }

    /// The usual one is still what it was taken for before.
    func testWesternTextsStayAsTheyWere() throws {
        for text in [
            "Alle Menschen sind frei und gleich an Würde und Rechten geboren. Größe: 5 €", "Tous les êtres humains naissent libres et égaux. L’œuvre, déjà vue, où ça ?",
            "Todos los seres humanos nacen libres. ¿Mañana? ¡Sí, señor!", "Todas as pessoas nascem livres. As ações são boas, põe a mão no coração.",
            "Artigo 18.º Toda a pessoa tem direito à", "Tutti gli esseri umani nascono liberi. Perché è così? Più su, laggiù, il caffè è lì.", "Alla människor är födda fria. Räksmörgås på en ö.",
            "Hvert menneske er født fritt. Æble, øl og ål.", "Hver maður er borinn frjáls. Það er þörf á því að þú farir.",
            "Tots els éssers humans neixen lliures. Això és bo, però l’acció…", "naïve café", "Résumé", "25 °C ± 2, 3 × 4 µm, © 2020", "Zoë",
        ] {
            try assertRead(text, "windows-1252")
        }
    }
}
