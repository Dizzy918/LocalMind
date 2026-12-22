//
//  PDFFilledIn.swift
//  LocalMind
//
//  What people put on a PDF: the values of a form's fields, typed text and
//  comments. PDFKit keeps them apart from the page's own text, so a filled-in
//  form used to be read as an empty one.
//

#if os(macOS)
import Foundation
import PDFKit

nonisolated enum PDFFilledIn {
    /// One line for each filled-in field, typed text or comment on `page`.
    static func lines(on page: PDFPage) -> [String] {
        page.annotations.compactMap { annotation in
            switch annotation.type?.replacingOccurrences(of: "/", with: "") {
            case "Widget": return field(annotation)
            case "FreeText": return oneLine(annotation.contents)
            case "Text", "Highlight", "Underline", "StrikeOut", "Squiggly", "Square", "Circle", "Ink":
                return oneLine(annotation.contents).map { "Comment: \($0)" }
            default: return nil
            }
        }
    }

    private static func field(_ annotation: PDFAnnotation) -> String? {
        let tooltip = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/TU")) as? String
        let label = oneLine(tooltip) ?? plainName(annotation.fieldName ?? "")
        let value: String?
        switch annotation.widgetFieldType {
        case .text:
            value = annotation.isPasswordField ? nil : oneLine(annotation.widgetStringValue)
        case .choice:
            value = oneLine(annotation.widgetStringValue)
        case .button:
            // Boxes left empty say nothing; push buttons never do.
            guard annotation.widgetControlType != .pushButtonControl, annotation.buttonWidgetState == .onState else { return nil }
            let choice = plainName(annotation.buttonWidgetStateString)
            value = ["", "On", "Yes", "1"].contains(choice) ? "Yes" : choice
        default:
            value = nil
        }
        guard let value else { return nil }
        return label.isEmpty ? value : "\(label): \(value)"
    }

    /// "form1[0].Page1[0].FullName[0]", as form makers name fields, is
    /// "FullName".
    static func plainName(_ name: String) -> String {
        let last = name.split(separator: ".").last.map(String.init) ?? name
        return last.replacingOccurrences(of: #"\[\d+\]$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func oneLine(_ text: String?) -> String? {
        guard let text else { return nil }
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : line
    }
}
#endif
