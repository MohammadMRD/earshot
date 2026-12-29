// Compressed sizes and LFS SHA-256 from TelegramMessenger/TinyASR.
export const BASE = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/fd84d0d9d53869464859e521b7e783ddae89f056/models/";
// Keep originalHash for the original hash-only cache. For new revisions set
// sha256 alongside it so users can upgrade directly from that release.
export const MODELS = [
  { file: "en-ru-uk.tzf", name: "English, Russian, Ukrainian", langs: ["en","ru","uk"],
    bytes: 33400935, originalHash: "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53" },
  { file: "en-es-it-pt.tzf", name: "Spanish, Italian, Portuguese", langs: ["es","it","pt"],
    bytes: 32201841, originalHash: "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20" },
  { file: "uz.tzf", name: "Uzbek", langs: ["uz-Latn","uz-Latin-Russian","uz-Cyrl"],
    bytes: 34192838, originalHash: "28593eb4d94907077162a508c3953913e25ee1ae7e1c49888812e86e4a955546" },
  { file: "fa.tzf", name: "Persian", langs: ["fa"],
    bytes: 35815690, originalHash: "88dce8f9af55e337f325834222808017fe5764a35e5a8ac52375b4779808e71f" },
  { file: "en-km.tzf", name: "Khmer", langs: ["km"],
    bytes: 30127841, originalHash: "3c967ecf85208ef859f8610084df306b844f01a82f072aeda1413f960774d590" },
  { file: "ar.tzf", name: "Arabic (standard + 11 dialects)", langs: ["ar","ar-EG","ar-Levantine","ar-Gulf","ar-IQ","ar-MA","ar-DZ","ar-TN","ar-LY","ar-SD","ar-YE","ar-MR"],
    bytes: 31288180, originalHash: "ab77dcb6a17fd2b4b0d0ecf1534f6b1147ab28dbabcd6e5a4c4340bdd5eeb4e3" },
  { file: "id-ms.tzf", name: "Indonesian, Malay", langs: ["id","ms"],
    bytes: 31307736, originalHash: "5f4dc3a9a59b4ffbac3dfcef3cbd487c1859cb3967f38c1400e7a85230ae7eac" },
  { file: "fr-de.tzf", name: "French, German", langs: ["fr","de"],
    bytes: 32274593, originalHash: "bad824503ae2250abab9004e36e863746e540209e01200a2294314e185a6b226" },
  { file: "zh.tzf", name: "Chinese (Simplified, Traditional)", langs: ["zh-Hans","zh-Hant"],
    bytes: 37248428, originalHash: "533cd1ccf30fc6f4e0308dfa81f80f0323bacc51a927c1850a24e7a8e176bb59" },
  { file: "tr-az.tzf", name: "Turkish, Azerbaijani", langs: ["tr","az"],
    bytes: 31313496, originalHash: "8c24de3262e4615cb0734a32be7ebf9e48eaddf60d9a9bfd4f95d16bb0691a78" },
  { file: "hi-mr-ur.tzf", name: "Hindi, Marathi, Urdu", langs: ["hi","hi-Deva","mr","mr-Deva","ur"],
    bytes: 31845582, originalHash: "e3e961db0dfb0fc7508b70015280a1e7aae97d5a458840ca08b7d475e59a94ed" },
  { file: "pl-cs-sk.tzf", name: "Polish, Czech, Slovak", langs: ["pl","cs","sk"],
    bytes: 31813763, originalHash: "66ecf9a7b787e9dc77e8b1eb56357e38f309101ea8c531825b34961f8da891fd" },
  { file: "bg-sr-hr-bs-sl-mk.tzf", name: "Bulgarian, Serbian, Croatian, Bosnian, Slovenian, Macedonian", langs: ["bg","sr","sr_latn","hr","bs","sl","mk"],
    bytes: 36792910, originalHash: "5a0818f88129b4ca15a6e5684901329a056661d9b8b8025d69ac8bb242d9d189" },
  { file: "ko.tzf", name: "Korean", langs: ["ko"],
    bytes: 37771646, originalHash: "90628502ceb88b0d06f7d47a0d01f2a2c5be7ff5df940050c8a58837396a24f0" },
  { file: "vi.tzf", name: "Vietnamese", langs: ["vi"],
    bytes: 36794068, originalHash: "57435cb0ccc03aabd571b15fe550dcb5474f7abc75d4e7f541aaa7d5cf6d25fe" },
  { file: "nl-sv-no-da-is-af.tzf", name: "Dutch, Swedish, Norwegian, Danish, Icelandic, Afrikaans", langs: ["nl","sv","no-Bokmål","no-Nynorsk","da","is","af"],
    bytes: 38278216, originalHash: "f3953e13b986071c11fc333ae6d9ca973fc0a67e9364fb5203e4ac7082e8d234" },
  { file: "ja.tzf", name: "Japanese (Standard, Hiragana, Katakana)", langs: ["ja","ja-Hira","ja-Kana"],
    bytes: 38764152, originalHash: "a45ae9ceefd835f445129186d305162ee40a2c7603b2c8bd762e4a51cbb303d7" },
  { file: "he.tzf", name: "Hebrew", langs: ["he"],
    bytes: 37799563, originalHash: "dcda824d137c690816796803af6dfccaab82beb3a1d9387e446803b12aa2d365" },
  { file: "kk-ky.tzf", name: "Kazakh, Kyrgyz", langs: ["kk","ky"],
    bytes: 37766858, originalHash: "9af0bc3bb49824d7c5e02a9f81118b19d5d8984af75479a8ab18e8e0ccc7bd12" },
  { file: "th-lo.tzf", name: "Thai, Lao", langs: ["th","lo"],
    bytes: 36804870, originalHash: "0293cfe94a3a344c308365e348570427d6436f7bcc737da961d69eedc4c2b7d8" },
  { file: "my.tzf", name: "Burmese", langs: ["my"],
    bytes: 35838550, originalHash: "d0deec7b8c745e5f66424c3b98e745d300b0c5f881372a040216dfcbdffda7ce" },
  { file: "gu-bn-pa-si-or-as.tzf", name: "Gujarati, Bengali, Punjabi, Sinhala, Odia, Assamese", langs: ["gu","bn","pa","si","or","as"],
    bytes: 38290793, originalHash: "5199fb8981ed019731d7baa1b078043607814b9c10ee76f0ef741a4583d9c83d" },
  { file: "ta-te-kn-ml.tzf", name: "Tamil, Telugu, Kannada, Malayalam", langs: ["ta","te","kn","ml"],
    bytes: 38749394, originalHash: "650a602c38c3472f0edc7aed79419fa059dc1b8887dc2e49e2333503add04853" },
  { file: "hu-fi-et.tzf", name: "Hungarian, Finnish, Estonian", langs: ["hu","fi","et"],
    bytes: 37774766, originalHash: "1a9748a89206e1dd0d34111d36e9c26e6ce81118da9258287601adcaaebca353" },
  { file: "ro-sq.tzf", name: "Romanian, Albanian", langs: ["ro","sq"],
    bytes: 36809390, originalHash: "3ded1e7a2330cf38ebabbf1521d90f91ab6f3c32fbf01be009910fc190546d91" },
  { file: "el.tzf", name: "Greek", langs: ["el"],
    bytes: 35845004, originalHash: "d3f8672c1908d2bcc34c92ee33b32ea89deea0c0e94559b923d5b4a7f3cc2361" },
  { file: "ka-hy.tzf", name: "Georgian, Armenian", langs: ["ka","hy"],
    bytes: 36813389, originalHash: "28977ea8f4dae34968e1bc8f717dc8c34773fdbad97e5991c4fa369e22e5d73b" },
  { file: "yue.tzf", name: "Cantonese", langs: ["yue"],
    bytes: 39728127, originalHash: "8e7cce5aed5c546930259bb7f0eb5073b72194c2a403775b5b30e00c32fec29e" },
  { file: "lt-lv.tzf", name: "Lithuanian, Latvian", langs: ["lt","lv"],
    bytes: 36807639, originalHash: "908d833e27a77289c20ff114b9567e45836d33eb7b79af037df649906b7d6991" },
  { file: "ku.tzf", name: "Kurdish (Kurmanji, Sorani)", langs: ["ku-Kurmanji","ku-Sorani"],
    bytes: 36787158, originalHash: "142e1985f19571e75761fecd7d40d27d67f6c21090e4245cdebbb28205b08ae8" },
  { file: "tt-ba.tzf", name: "Tatar, Bashkir", langs: ["tt","ba"],
    bytes: 37754681, originalHash: "3417ec872ce7cd9fff0935534a01d788d05b66d5c3e1b6c84f2b46d020442052" },
  { file: "mn.tzf", name: "Mongolian", langs: ["mn"],
    bytes: 36715471, originalHash: "4ad0c074a4996f2e7de27a96504b5967fb53dc218b1c701c7c7b34d87f50f295" },
  { file: "tg.tzf", name: "Tajik", langs: ["tg"],
    bytes: 36742394, originalHash: "362f72d70df36b7c7dfeb78b440165d2c3035468dcb39eed0997aa371ebe2f69" },
  { file: "tk.tzf", name: "Turkmen", langs: ["tk"],
    bytes: 36778359, originalHash: "17c8a03f92f6a80f3d20536fea81b685b8fe801f7b2226c767cf0f27fb27c967" },
  { file: "am.tzf", name: "Amharic", langs: ["am"],
    bytes: 36730123, originalHash: "51a75b6df8bdc1b1d220015c5a9849499dfe63b8e1c59b7e9d4fa5777f6bb827" },
  { file: "be.tzf", name: "Belarusian", langs: ["be"],
    bytes: 36771925, originalHash: "550c75a2e67f7d9a8f9a294a30d174ea3d4e6823035ce7905581f034c406f744" },
  { file: "bn.tzf", name: "Bengali", langs: ["bn"],
    bytes: 35834382, originalHash: "acf676cdf33b97072f83224a5af7af105f1a4d86d7e448b6a4afc5d387cba791" },
  { file: "en-fa.tzf", name: "English, Persian (legacy)", langs: ["en","fa"],
    bytes: 30111631, originalHash: "026ec5da9f9eede7619f2c18e1fe2766a389dd6368f998572d2edc7cb9e36411" },
].map(m => ({ sha256: m.originalHash, ...m }));

const NAMES = { en: "English", ru: "Русский", uk: "Українська", es: "Español", it: "Italiano", pt: "Português", uz: "Oʻzbekcha", fa: "فارسی", km: "ខ្មែរ", ar: "العربية", id: "Bahasa Indonesia", ms: "Bahasa Melayu", fr: "Français", de: "Deutsch", zh: "中文", tr: "Türkçe", az: "Azərbaycan dili", hi: "हिन्दी", mr: "मराठी", ur: "اردو", pl: "Polski", cs: "Čeština", sk: "Slovenčina", bg: "Български", sr: "Српски", sr_latn: "Srpski (Latinica)", hr: "Hrvatski", bs: "Bosanski", sl: "Slovenščina", mk: "Македонски", gu: "ગુજરાતી", bn: "বাংলা", pa: "ਪੰਜਾਬੀ", si: "සිංහල", or: "ଓଡ଼ିଆ", as: "অসমীয়া", ta: "தமிழ்", te: "తెలుగు", kn: "ಕನ್ನಡ", ml: "മലയാളം", hu: "Magyar", fi: "Suomi", et: "Eesti", ro: "Română", sq: "Shqip", el: "Ελληνικά", ka: "ქართული", hy: "Հայերեն", yue: "廣東話", lt: "Lietuvių", lv: "Latviešu", ku: "Kurdî", kmr: "Kurmancî", ckb: "کوردیی ناوەندی", tt: "Татарча", ba: "Башҡортса", mn: "Монгол", tg: "Тоҷикӣ", tk: "Türkmençe", am: "አማርኛ", be: "Беларуская" };

// Prefer the first pack for shared languages (including Bengali and Persian).
export const MODEL_OF = Object.create(null);
for (const [i, model] of MODELS.entries()) {
  for (const lang of model.langs) {
    MODEL_OF[lang] ??= i;
    MODEL_OF[lang.split("-")[0]] ??= i;
  }
}
Object.assign(MODEL_OF, { nn: MODEL_OF.no, kmr: MODEL_OF.ku, ckb: MODEL_OF.ku });

export const base = t => t.split("-")[0].toLowerCase();
function variantName(tag) {
  const p = tag.split("-").slice(1);
  if (!p.length) return null;
  const ui = navigator.language || "en";
  const dn = type => { try { return new Intl.DisplayNames([ui], { type, fallback: "none" }); } catch { return null; } };
  const known = p.map(s => { try { return /^[A-Za-z]{4}$/.test(s) ? dn("script")?.of(s) : /^([A-Za-z]{2}|\d{3})$/.test(s) ? dn("region")?.of(s) : undefined; } catch { return undefined; } });
  const cap = s => s.charAt(0).toUpperCase() + s.slice(1).toLowerCase();
  return (known.every(Boolean) ? known.map(s => s.charAt(0).toUpperCase() + s.slice(1)) : p.map(cap)).join(", ");
}
export const langName = l => {
  const b = base(l), v = variantName(l);
  const name = NAMES[b] || (() => { try { return new Intl.DisplayNames([b], { type: "language" }).of(b); } catch { return b; } })();
  return v ? `${name} (${v})` : name;
};
const CODES = { nn: "no-Nynorsk", kmr: "ku-Kurmanji", ckb: "ku-Sorani" };
export function code(file, l) {
  const M = MODELS.find(m => m.file === file);
  l = CODES[l] || l;
  return M.langs.includes(l) ? l : variantOf(M, l);
}
function variantOf(M, l) {
  const v = M.langs.filter(t => base(t) === l);
  let picked = null;
  try { picked = localStorage.getItem("tinyasr.variant." + l); } catch {}
  return v.includes(picked) ? picked : v[0] || l;
}
