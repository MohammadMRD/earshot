import Foundation
import EarshotCore

// Each language by its own name, as in the web app (web/public/packs.js).
private let names: [String: String] = [
  "en": "English", "ru": "Русский", "uk": "Українська", "es": "Español", "it": "Italiano", "pt": "Português",
  "uz": "Oʻzbekcha", "fa": "فارسی", "km": "ខ្មែរ", "ar": "العربية", "id": "Bahasa Indonesia", "ms": "Bahasa Melayu",
  "fr": "Français", "de": "Deutsch", "zh": "中文", "tr": "Türkçe", "az": "Azərbaycan dili", "hi": "हिन्दी",
  "mr": "मराठी", "ur": "اردو", "pl": "Polski", "cs": "Čeština", "sk": "Slovenčina", "bg": "Български", "sr": "Српски",
  "sr_latn": "Srpski (Latinica)", "hr": "Hrvatski", "bs": "Bosanski", "sl": "Slovenščina", "mk": "Македонски",
  "gu": "ગુજરાતી", "bn": "বাংলা", "pa": "ਪੰਜਾਬੀ", "si": "සිංහල", "or": "ଓଡ଼ିଆ", "as": "অসমীয়া", "ta": "தமிழ்",
  "te": "తెలుగు", "kn": "ಕನ್ನಡ", "ml": "മലയാളം", "hu": "Magyar", "fi": "Suomi", "et": "Eesti", "ro": "Română",
  "sq": "Shqip", "el": "Ελληνικά", "ka": "ქართული", "hy": "Հայերեն", "yue": "廣東話", "lt": "Lietuvių", "lv": "Latviešu",
  "ku": "Kurdî", "kmr": "Kurmancî", "ckb": "کوردیی ناوەندی", "tt": "Татарча", "ba": "Башҡортса", "mn": "Монгол",
  "tg": "Тоҷикӣ", "tk": "Türkmençe", "am": "አማርኛ", "be": "Беларуская",
]

private func base(_ code: String) -> String { String(code.split(separator: "-")[0]) }

func langName(_ code: String) -> String {
  let name = names[base(code)] ?? Locale(identifier: base(code)).localizedString(forLanguageCode: base(code)) ?? code
  let parts = code.split(separator: "-").dropFirst().map(String.init)
  if parts.isEmpty { return name }
  let variant = parts.map { p in
    (p.count == 4 ? Locale.current.localizedString(forScriptCode: p) : p.count == 2 ? Locale.current.localizedString(forRegionCode: p) : nil) ?? p.capitalized
  }
  return "\(name) (\(variant.joined(separator: ", ")))"
}

func isRTL(_ code: String?) -> Bool { code.map { ["ar", "fa", "he", "ur", "ckb"].contains(base($0)) || $0 == "ku-Sorani" } ?? false }

extension Pack {
  /// Each language once: "العربية" stands for its dialects.
  var nativeNames: [String] {
    var seen = [String]()
    for l in langs { let n = names[base(l)] ?? langName(base(l)); if !seen.contains(n) { seen.append(n) } }
    return seen
  }
  func matches(_ query: String) -> Bool {
    let q = fold(query)
    return q.isEmpty || fold(([name] + langs + langs.map(langName)).joined(separator: " ")).contains(q)
  }
}

/// For searching: without case and accents, and with one spelling for what Persian and Arabic keyboards write differently.
func fold(_ s: String) -> String {
  let t = s.trimmingCharacters(in: .whitespaces).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
  guard t.unicodeScalars.contains(where: { $0.value >= 0x600 }) else { return t }
  var out = String.UnicodeScalarView()
  for c in t.unicodeScalars {
    switch c.value {
    case 0x64A, 0x649: out.append("ی")
    case 0x643: out.append("ک")
    case 0x629, 0x6C0, 0x6D5: out.append("ه")
    case 0x660...0x669: out.append(Unicode.Scalar(UInt8(c.value - 0x660 + 48)))
    case 0x6F0...0x6F9: out.append(Unicode.Scalar(UInt8(c.value - 0x6F0 + 48)))
    case 0x640, 0x200C, 0x200D, 0x64B...0x65F, 0x670: break  // joiners, and marks that are often left out
    default: out.append(c)
    }
  }
  return String(out)
}
func megabytes(_ n: Int) -> String { String(format: n < 100_000_000 ? "%.1f MB" : "%.0f MB", Double(n) / 1e6) }
/// Whole seconds. A damaged file can hold any number, and Int() ends the app on one it cannot hold.
func whole(_ s: Double) -> Int { s > 0 ? Int(min(s, 1e9)) : 0 }
func clock(_ s: Double) -> String {
  let t = whole(s)
  return t < 3600 ? String(format: "%d:%02d", t / 60, t % 60) : String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
}

func isBreak(_ w: Word) -> Bool { !w.text.isEmpty && w.text.allSatisfy { $0 == "\n" } }
/// What goes between two words of one speaker.
func gap(_ prev: Word?, _ w: Word) -> String { prev == nil || w.join || isBreak(w) || isBreak(prev!) ? "" : " " }
func plain(_ words: [Word]) -> String {
  var out = "", prev: Word?
  for w in words { out += gap(prev, w) + w.text; prev = w }
  return out
}
