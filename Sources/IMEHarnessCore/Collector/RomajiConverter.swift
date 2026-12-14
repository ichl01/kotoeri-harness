import Foundation

public enum RomajiConverter {
    private static let table3: [String: String] = [
        "kya": "きゃ", "kyi": "きぃ", "kyu": "きゅ", "kye": "きぇ", "kyo": "きょ",
        "sha": "しゃ", "shi": "し", "shu": "しゅ", "she": "しぇ", "sho": "しょ",
        "sya": "しゃ", "syi": "しぃ", "syu": "しゅ", "sye": "しぇ", "syo": "しょ",
        "cha": "ちゃ", "chi": "ち", "chu": "ちゅ", "che": "ちぇ", "cho": "ちょ",
        "tya": "ちゃ", "tyi": "ちぃ", "tyu": "ちゅ", "tye": "ちぇ", "tyo": "ちょ",
        "cya": "ちゃ", "cyi": "ちぃ", "cyu": "ちゅ", "cye": "ちぇ", "cyo": "ちょ",
        "tsu": "つ", "tsa": "つぁ", "tsi": "つぃ", "tse": "つぇ", "tso": "つぉ",
        "tha": "てゃ", "thi": "てぃ", "thu": "てゅ", "the": "てぇ", "tho": "てょ",
        "dha": "でゃ", "dhi": "でぃ", "dhu": "でゅ", "dhe": "でぇ", "dho": "でょ",
        "nya": "にゃ", "nyi": "にぃ", "nyu": "にゅ", "nye": "にぇ", "nyo": "にょ",
        "hya": "ひゃ", "hyi": "ひぃ", "hyu": "ひゅ", "hye": "ひぇ", "hyo": "ひょ",
        "mya": "みゃ", "myi": "みぃ", "myu": "みゅ", "mye": "みぇ", "myo": "みょ",
        "rya": "りゃ", "ryi": "りぃ", "ryu": "りゅ", "rye": "りぇ", "ryo": "りょ",
        "gya": "ぎゃ", "gyi": "ぎぃ", "gyu": "ぎゅ", "gye": "ぎぇ", "gyo": "ぎょ",
        "jya": "じゃ", "jyi": "じぃ", "jyu": "じゅ", "jye": "じぇ", "jyo": "じょ",
        "zya": "じゃ", "zyi": "じぃ", "zyu": "じゅ", "zye": "じぇ", "zyo": "じょ",
        "dya": "ぢゃ", "dyi": "ぢぃ", "dyu": "ぢゅ", "dye": "ぢぇ", "dyo": "ぢょ",
        "bya": "びゃ", "byi": "びぃ", "byu": "びゅ", "bye": "びぇ", "byo": "びょ",
        "pya": "ぴゃ", "pyi": "ぴぃ", "pyu": "ぴゅ", "pye": "ぴぇ", "pyo": "ぴょ",
        "fya": "ふゃ", "fyu": "ふゅ", "fyo": "ふょ",
        "vya": "ゔゃ", "vyu": "ゔゅ", "vyo": "ゔょ",
        "wha": "うぁ", "whi": "うぃ", "whu": "う", "whe": "うぇ", "who": "うぉ",
        "xtu": "っ", "ltu": "っ", "xts": "っ",
        "xya": "ゃ", "xyu": "ゅ", "xyo": "ょ",
        "lya": "ゃ", "lyu": "ゅ", "lyo": "ょ",
        "xwa": "ゎ", "lwa": "ゎ"
    ]

    private static let table2: [String: String] = [
        "ka": "か", "ki": "き", "ku": "く", "ke": "け", "ko": "こ",
        "sa": "さ", "si": "し", "su": "す", "se": "せ", "so": "そ",
        "ta": "た", "ti": "ち", "tu": "つ", "te": "て", "to": "と",
        "na": "な", "ni": "に", "nu": "ぬ", "ne": "ね", "no": "の",
        "ha": "は", "hi": "ひ", "hu": "ふ", "he": "へ", "ho": "ほ",
        "ma": "ま", "mi": "み", "mu": "む", "me": "め", "mo": "も",
        "ya": "や", "yi": "い", "yu": "ゆ", "ye": "いぇ", "yo": "よ",
        "ra": "ら", "ri": "り", "ru": "る", "re": "れ", "ro": "ろ",
        "wa": "わ", "wi": "うぃ", "wu": "う", "we": "うぇ", "wo": "を",
        "ga": "が", "gi": "ぎ", "gu": "ぐ", "ge": "げ", "go": "ご",
        "za": "ざ", "zi": "じ", "zu": "ず", "ze": "ぜ", "zo": "ぞ",
        "da": "だ", "di": "ぢ", "du": "づ", "de": "で", "do": "ど",
        "ba": "ば", "bi": "び", "bu": "ぶ", "be": "べ", "bo": "ぼ",
        "pa": "ぱ", "pi": "ぴ", "pu": "ぷ", "pe": "ぺ", "po": "ぽ",
        "ja": "じゃ", "ji": "じ", "ju": "じゅ", "je": "じぇ", "jo": "じょ",
        "fa": "ふぁ", "fi": "ふぃ", "fu": "ふ", "fe": "ふぇ", "fo": "ふぉ",
        "va": "ゔぁ", "vi": "ゔぃ", "vu": "ゔ", "ve": "ゔぇ", "vo": "ゔぉ",
        "ca": "か", "ci": "し", "cu": "く", "ce": "せ", "co": "こ",
        "xa": "ぁ", "xi": "ぃ", "xu": "ぅ", "xe": "ぇ", "xo": "ぉ",
        "la": "ぁ", "li": "ぃ", "lu": "ぅ", "le": "ぇ", "lo": "ぉ",
        "nn": "ん", "n'": "ん", "xn": "ん"
    ]

    private static let table1: [Character: String] = [
        "a": "あ", "i": "い", "u": "う", "e": "え", "o": "お", "-": "ー"
    ]

    private static let vowelsAndY: Set<Character> = ["a", "i", "u", "e", "o", "y", "'"]
    private static let sokuonConsonants: Set<Character> = [
        "b", "c", "d", "f", "g", "h", "j", "k", "m", "p", "q", "r", "s", "t", "v", "w", "x", "z"
    ]

    public static func toHiragana(_ rawRomaji: String) -> String? {
        let chars = Array(rawRomaji.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
        guard !chars.isEmpty else { return nil }

        var output = ""
        var i = 0
        while i < chars.count {
            let ch = chars[i]

            if let single = table1[ch] {
                output.append(single)
                i += 1
                continue
            }

            if i + 3 <= chars.count {
                let s3 = String(chars[i..<(i + 3)])
                if let mapped = table3[s3] {
                    output.append(mapped)
                    i += 3
                    continue
                }
            }

            if i + 2 <= chars.count {
                let s2 = String(chars[i..<(i + 2)])
                if let mapped = table2[s2] {
                    output.append(mapped)
                    i += 2
                    continue
                }
            }

            // Double consonant -> sokuon (っ), e.g. kk, tt, ss, pp
            if i + 1 < chars.count && ch == chars[i + 1] && sokuonConsonants.contains(ch) {
                output.append("っ")
                i += 1
                continue
            }

            // Single 'n' followed by non-vowel/non-y or end of string -> ん
            if ch == "n" {
                if i + 1 == chars.count || !vowelsAndY.contains(chars[i + 1]) {
                    output.append("ん")
                    i += 1
                    continue
                }
            }

            // Unrecognized character or incomplete romaji sequence
            return nil
        }

        let normalized = CSVGenerator.normalizeReading(output)
        return (try? CSVGenerator.validateReading(normalized))
    }
}
