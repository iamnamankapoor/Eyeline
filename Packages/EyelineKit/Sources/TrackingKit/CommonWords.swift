/// Word lists in normalised (spoken-token) form.
enum CommonWords {
    /// Words that carry little evidence about where in a script the speaker is, because any speech,
    /// on-script or not, is full of them. A run of these alone must not move the prompter.
    static let function: Set<String> = [
        "a", "an", "the", "and", "or", "but", "so", "if", "then", "than", "that", "this", "these", "those",
        "of", "in", "on", "at", "to", "for", "from", "by", "with", "about", "as", "into", "over", "up", "down", "out",
        "is", "are", "was", "were", "be", "been", "being", "am", "do", "does", "did", "have", "has", "had",
        "will", "would", "can", "could", "should", "shall", "may", "might", "must", "not", "no", "yes",
        "i", "me", "my", "we", "us", "our", "you", "your", "he", "him", "his", "she", "her", "it", "its",
        "they", "them", "their", "what", "which", "who", "when", "where", "why", "how", "there", "here",
        "all", "some", "any", "just", "very", "really", "also", "too", "now", "well", "like", "okay", "right",
        "know", "mean", "think", "get", "got", "go", "going", "one", "thing", "things", "kind", "lot", "let",
        "say", "said", "want", "see", "look", "make", "way", "back", "more", "much", "even", "because",
        "actually", "basically", "thank", "thanks", "yeah", "oh", "again", "only", "other", "each", "every",
    ]

    /// Everyday vocabulary. A word outside this set (and not a function word) is a candidate
    /// recogniser hint because it is the kind of word recognisers get wrong.
    static let everyday: Set<String> = function.union([
        "about", "after", "before", "first", "last", "next", "new", "old", "good", "great", "best", "better",
        "big", "small", "long", "little", "high", "low", "time", "times", "year", "years", "day", "days",
        "week", "weeks", "month", "months", "people", "person", "team", "work", "works", "working", "start",
        "started", "today", "tomorrow", "yesterday", "help", "helps", "need", "needs", "use", "used", "using",
        "take", "takes", "give", "gives", "find", "found", "tell", "told", "ask", "asked", "show", "shows",
        "try", "tried", "call", "called", "keep", "put", "come", "came", "made", "many", "most", "few",
        "same", "different", "part", "place", "point", "number", "money", "price", "cost", "pay", "paid",
        "free", "plan", "plans", "life", "world", "home", "hand", "money", "story", "question", "questions",
        "answer", "idea", "ideas", "problem", "problems", "change", "changes", "real", "sure", "still",
        "never", "always", "often", "sometimes", "maybe", "every", "everyone", "everything", "something",
        "nothing", "someone", "anyone", "anything", "already", "almost", "enough", "together", "between",
        "under", "through", "during", "without", "while", "until", "since", "around", "where", "away",
        "today", "minute", "minutes", "hour", "hours", "second", "seconds", "line", "word", "words",
        "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "hundred", "thousand",
        "million", "percent", "dollars", "dollar", "last", "own", "end", "open", "close", "read", "write",
        "learn", "learned", "feel", "felt", "love", "hard", "easy", "simple", "fast", "slow", "quick",
        "build", "built", "run", "save", "spend", "grow", "grew", "lose", "lost", "win", "won", "move",
        "moved", "talk", "talked", "listen", "watch", "wait", "stop", "turn", "bring", "brought", "buy",
        "sell", "sold", "send", "sent", "set", "bit", "lot", "lots", "whole", "half", "next", "early", "late",
    ])
}
