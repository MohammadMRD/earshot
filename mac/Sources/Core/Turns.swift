import Foundation

/// Merges two word lists into a conversation. Whoever is speaking keeps the floor until the sentence ends, they
/// pause, or the other side has waited a while, so that a "yeah" in between does not cut a sentence in two.
/// Each choice looks only at the next word of either side, so words added later never reorder earlier ones.
public func turns(me: [Word], others: [Word]) -> [Turn] {
    let lists = [me, others], speakers = [Speaker.me, .others]
    var next = [0, 0], result = [Turn]()
    while true {
        let heads = (0...1).map { next[$0] < lists[$0].count ? lists[$0][next[$0]] : nil }
        var side: Int
        switch (heads[0], heads[1]) {
        case (nil, nil): return result
        case (_, nil): side = 0
        case (nil, _): side = 1
        case let (a?, b?):
            side = a.start <= b.start ? 0 : 1
            if let turn = result.last, let last = turn.words.last {
                let now = turn.speaker == .me ? 0 : 1, own = [a, b][now], other = [a, b][1 - now]
                let open = !(last.text.last.map { ".?!؟。？！।…\n".contains($0) } ?? false)
                let goesOn = open && own.start - last.end <= 0.6 && own.start - other.start <= 1.5
                if goesOn || own.text.allSatisfy(\.isNewline) { side = now }
            }
        }
        let word = lists[side][next[side]]
        next[side] += 1
        if result.last?.speaker == speakers[side] { result[result.count - 1].words.append(word) }
        else { result.append(Turn(speaker: speakers[side], words: [word])) }
    }
}
