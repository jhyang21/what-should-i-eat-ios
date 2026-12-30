import Foundation

/// Where a word wider than its column may break (DesignDoc.md, section 6).
/// SwiftUI breaks such a word after any letter and draws no hyphen, so each
/// one the app ships has its syllables here, and `WSIEWords` draws it with
/// soft hyphens where it has to. The catalogue, copied text and VoiceOver
/// keep the plain word.
///
/// `scripts/tests/test_word_breaks.py` measures every dish name, fixed title
/// and licence word in the shipped fonts against its narrowest column at each
/// text size, and fails for one that overflows and is not here, or whose
/// longest piece still does not fit.
nonisolated enum WSIEWordBreaks {
    /// A hyphen marks each break. Breaks fall between syllables, and no piece
    /// is shorter than two letters: "cali-for-nia", not "cal-i-for-nia".
    static let table = """
        acei-tu-nas ac-knowl-edge-ments ad-ven-tur-ous af-ford-able amer-ican an-ti-cu-chos as-so-ciat-ed
        av-go-le-mo-no be-yay-ne-tu bi-bim-bap black-ened bok-keum-bap bot-tom-less break-fast bri-ga-dei-ros
        brus-chet-ta but-ter-milk cai-pi-ri-nha cali-for-nia cap-puc-ci-no cara-mel-ized car-bo-na-ra
        ca-rib-bean ca-sa-mien-to cau-li-flow-er cham-pi-no-nes cham-pi-ño-nes cheese-burg-er cheese-cake
        cheese-steak chi-cha-rron chi-cha-rrón chi-la-qui-les choco-late com-bi-na-tion con-di-tions
        con-nec-tion con-tract copy-right corn-bread cro-que-tas cro-quettes cu-cum-ber docu-men-ta-tion
        dol-ma-des dum-pling dum-plings eda-ma-me en-chi-la-das es-co-vitch ethi-opian euro-pean every-thing
        fa-so-la-kia fet-tuc-ci-ne gaz-pa-cho gha-noush gi-na-ta-ang grape-fruit gua-ca-mo-le ham-burg-er
        hash-browns ho-bak-juk huan-caí-na hush-pup-pies im-pres-sion im-prove-ment in-clud-ing jam-ba-la-ya
        japa-nese kef-te-da-kia kong-guk-su lah-ma-joun leba-nese lem-on-ade lem-on-grass lou-kou-ma-des
        maca-ro-ni maca-rons ma-la-sa-das ma-na-keesh ma-na-kish mar-ga-ri-ta mar-ga-ri-tas mar-ghe-ri-ta
        mari-nat-ed mas-sa-man ma-za-mo-rra meat-balls me-dames medi-ter-ra-nean mer-chant-abil-ity milk-shake
        milk-shakes mine-stro-ne mi-ta-ra-shi mous-sa-ka mu-ham-ma-ra mu-jad-da-ra mush-room mush-rooms
        naeng-myeon non-in-fringe-ment oth-er-wise pai-da-kia pan-cakes par-me-san par-mi-gia-na par-tic-ular
        pas-te-li-tos pep-per-oni per-mis-sion pi-ca-ro-nes pi-mien-tos pine-ap-ple plan-tains por-tu-guese
        pot-stick-ers pump-kin que-sa-bi-rria que-sa-di-lla que-sa-di-llas ra-myeon ran-che-ros rata-tou-ille
        rec-og-nised re-quire-ments res-tau-rant re-stric-tion re-stric-tions sal-va-do-ran sal-va-do-re-na
        sal-va-do-re-ña sam-gyeop-sal sand-wich sand-wich-es shak-shou-ka shak-shu-ka sha-war-ma soft-ware
        some-thing south-ern spa-ghet-ti spa-na-ko-pi-ta steak-house steak-hous-es sub-li-cense sub-stan-tial
        tab-bou-leh tai-wan-ese to-ma-toes trini-dad-ian tteok-bok-ki ume-bo-shi vege-ta-ble vege-tar-ian
        ver-mi-cel-li viet-nam-ese war-ran-ties war-ran-ty whole-some worces-ter-shire ya-chae-jeon
        """

    static let softHyphen: Character = "\u{00AD}"

    private static let breaks: [String: [Int]] = {
        var out: [String: [Int]] = [:]
        for entry in table.split(whereSeparator: \.isWhitespace) {
            let pieces = entry.split(separator: "-").map(\.count)
            var at = 0
            out[entry.filter { $0 != "-" }] = pieces.dropLast().map { at += $0; return at }
        }
        return out
    }()

    /// `text` with a soft hyphen at each break of each word in the table.
    static func drawn(_ text: String) -> String {
        var out = ""
        var word = ""
        func endWord() {
            let at = breaks[word.lowercased()] ?? []
            for (index, letter) in word.enumerated() {
                if at.contains(index) { out.append(softHyphen) }
                out.append(letter)
            }
            word = ""
        }
        for character in text {
            if character.isLetter {
                word.append(character)
            } else {
                endWord()
                out.append(character)
            }
        }
        endWord()
        return out
    }

    /// The parts of `text` a line never breaks inside: it breaks at a space
    /// (not a no-break space) and after a hyphen.
    static func words(_ text: String) -> [String] {
        text.split { $0 == " " || $0 == "\n" }
            .flatMap { hyphenated($0.split(separator: "-", omittingEmptySubsequences: false)) }
            .filter { !$0.isEmpty }
    }

    /// The parts of `text` once each word in the table may break: every piece
    /// but a word's last ends in the hyphen it is drawn with.
    static func pieces(_ text: String) -> [String] {
        words(drawn(text)).flatMap { hyphenated($0.split(separator: softHyphen)) }
    }

    /// `parts` with a hyphen after each but the last.
    private static func hyphenated(_ parts: [Substring]) -> [String] {
        parts.enumerated().map { $0.offset < parts.count - 1 ? $0.element + "-" : String($0.element) }
    }
}
