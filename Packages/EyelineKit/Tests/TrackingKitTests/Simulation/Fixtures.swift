import Foundation
@testable import TrackingKit

/// A test script with the reading structure the simulator needs: where paragraphs and sentences start.
struct Fixture: Sendable {
    let name: String
    let markdown: String
    let words: [ScriptWord]
    /// Display indices of the first spoken word of each paragraph.
    let paragraphStarts: [Int]
    /// Display indices of the first spoken word of each sentence.
    let sentenceStarts: [Int]
    let script: PreparedScript

    var spokenWordCount: Int { words.filter(\.isSpoken).count }

    /// Parses a small Markdown subset: `#` headings start sections and are not spoken, `[bracketed]`
    /// cues are not spoken, blank lines separate paragraphs.
    init(name: String, markdown: String) {
        var words: [ScriptWord] = []
        var paragraphStarts: [Int] = []
        var sentenceStarts: [Int] = []
        var section = 0
        var sawContent = false
        var newParagraph = true
        var newSentence = true
        var inCue = false

        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                newParagraph = true
                continue
            }
            if trimmed.hasPrefix("#") {
                if sawContent { section += 1 }
                sawContent = true
                for piece in trimmed.split(separator: " ") {
                    words.append(ScriptWord(text: String(piece), isSpoken: false, section: section))
                }
                newParagraph = true
                newSentence = true
                continue
            }
            sawContent = true
            for piece in trimmed.split(separator: " ") {
                let text = String(piece)
                if text.hasPrefix("[") { inCue = true }
                let spoken = !inCue
                if text.contains("]") { inCue = false }
                if spoken {
                    if newParagraph { paragraphStarts.append(words.count) }
                    if newParagraph || newSentence { sentenceStarts.append(words.count) }
                    newParagraph = false
                    newSentence = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"')")).last.map { ".!?".contains($0) } ?? false
                }
                words.append(ScriptWord(text: text, isSpoken: spoken, section: section))
            }
        }
        self.name = name
        self.markdown = markdown
        self.words = words
        self.paragraphStarts = paragraphStarts
        self.sentenceStarts = sentenceStarts
        script = PreparedScript(words: words)
    }

    static let all: [Fixture] = [salesPitch, courseLesson, founderUpdate]

    static let salesPitch = Fixture(name: "sales pitch", markdown: """
    # Opening
    Good afternoon, everyone, and thank you for making the time. [smile] My name is Dana Whitfield, and I lead partnerships at Ledgerly. For the next fifteen minutes I want to show you how teams like yours close their books in two days instead of ten.

    Let me start with a question. How many hours did your finance team spend last month chasing receipts? When we asked 2,400 small businesses that question in our 2024 survey, the median answer was 31 hours. That's almost a full working week, every month, spent copying numbers from one screen to another.

    # The problem
    Here's the thing. Most bookkeeping software was designed for accountants, not for the people who actually spend the money. So receipts sit in inboxes, invoices get paid twice, and the month-end close turns into a scavenger hunt. Priya Raman, the CFO of Northwind Bakery, told us her team used to keep a spreadsheet just to track which spreadsheets were up to date. [pause] Thank you, Priya, for letting me share that.

    The cost isn't only time. Late payments cost Northwind roughly $18,000 a year in fees, and their auditors flagged 47 mismatched transactions in a single quarter. None of that is unusual. It's what happens when the tools don't talk to each other.

    # The product
    Let me show you what Ledgerly does differently. [click to demo] First, every card swipe, bank transfer, and invoice lands in one feed within 90 seconds. Second, our matching engine pairs each transaction with its receipt automatically. Across 1.2M invoices processed last quarter, it matched 98.6% without anyone touching them. Third, anything it can't match goes to the person who made the purchase, not to your accountant, with a one-tap way to fix it from their phone.

    Let me show you the approvals screen. Your managers see a single list: who spent what, on which project, and whether it's within budget. They approve with one click, and the entry posts to your general ledger in QuickBooks, Xero, or NetSuite. No exports, no copy and paste, and no Friday afternoon reconciliation sessions.

    And because everything is matched as it happens, closing the month stops being an event. Northwind went from a ten-day close to a two-day close in their 3rd month with us. Their controller, Marcus Oyelaran, put it simply: the close is now a review, not a rescue.

    # Pricing
    Now let's talk about pricing, because I know that's the question on your mind. The Starter plan is $39 per month for up to five users. It includes the unified feed, automatic matching, and mobile receipts. The Growth plan is $99 per month for up to twenty-five users, and it adds approval workflows, multi-entity support, and priority support with a 4-hour response time. For larger teams, our Enterprise plan is priced per entity, and it includes single sign-on, custom roles, and a dedicated success manager.

    Every plan starts with a 14-day free trial, and you don't need a credit card to begin. If you sign up before the end of the quarter, we'll take 30% off your first year on the Growth plan. That works out to about $69 per month, which most teams recover in the first week from avoided late fees alone.

    Let me show you the numbers for a team your size. With 12 people submitting expenses, an average of 400 transactions a month, and a finance team of two, Ledgerly saves roughly 26 hours a month. At a loaded cost of $55 an hour, that's $1,430 a month, or more than $17,000 a year, against a subscription cost of under $1,200.

    # Security
    I know security matters to you as much as it matters to us. Ledgerly is SOC 2 Type II certified, all data is encrypted at rest and in transit, and we never store full card numbers. Dr. Elena Vasquez, our head of security, publishes a report every quarter, and I'm happy to send you the latest one after this call.

    # Next steps
    So here's what I'd suggest. [pause] Let's set up a 30-minute working session next Tuesday at 3:30 PM with your controller. We'll connect a sandbox to your real bank feeds, and you'll see your own transactions matched before the call ends. If it doesn't save you time, you'll know within the first week, and it won't have cost you anything.

    Thank you again for your time today. I'd love to hear your questions, and I'd love to hear what a two-day close would mean for your team. Thank you.
    """)

    static let courseLesson = Fixture(name: "course lesson", markdown: """
    # Lesson 3: Compound interest
    Welcome back. In the last lesson we looked at simple interest, where you earn the same amount every year. Today we're going to look at compound interest, which is the reason a small habit started early can beat a big habit started late. By the end of this lesson you'll be able to calculate it by hand, and you'll understand why Albert Einstein supposedly called it the eighth wonder of the world. [show title slide]

    Let's start with a definition. Compound interest means you earn interest on your interest. In other words, every time interest is added to your balance, the next calculation uses the new, larger balance. Simple interest grows in a straight line. Compound interest grows in a curve that gets steeper over time.

    # A worked example
    Let's work through an example together. Suppose you deposit $1,000 in an account that pays 5% per year, compounded once a year. At the end of the 1st year, you earn 5% of $1,000, which is $50. Your balance is now $1,050.

    In the 2nd year, you earn 5% of $1,050, not 5% of $1,000. That's $52.50, so your balance becomes $1,102.50. The extra $2.50 is interest on last year's interest. It looks tiny, and in the second year it is tiny. Let's pause here and notice that the difference is small at first. That's the part people get wrong. They look at the first few years, see almost no difference, and give up.

    Now let's jump ahead. After 10 years at 5%, your $1,000 becomes about $1,629. With simple interest it would be $1,500. After 30 years, compound interest gives you about $4,322, while simple interest gives you $2,500. The gap keeps widening, and it widens faster every year.

    # The formula
    Here is the formula. [show formula] The future value equals the principal, times one plus the rate, raised to the power of the number of years. If you write it with letters, it's A equals P times one plus r, to the power of n. P is the principal, r is the annual rate as a decimal, and n is the number of years.

    Let's check it with our example. P is 1,000, r is 0.05, and n is 10. One plus 0.05 is 1.05. Raise 1.05 to the power of 10 and you get about 1.629. Multiply by 1,000 and you get $1,629, which matches what we found before. In other words, the formula is just a shortcut for doing the year-by-year calculation many times.

    # Compounding frequency
    So far we've compounded once a year. Many accounts compound monthly or even daily. When interest compounds monthly, you divide the annual rate by 12 and multiply the number of years by 12. At 5% compounded monthly for 10 years, $1,000 grows to about $1,647, which is $18 more than annual compounding. Let's pause here, because this surprises people. Compounding more often helps, but much less than you might think. The rate and the time matter far more than the frequency.

    # The rule of 72
    There's a quick mental shortcut called the rule of 72. Divide 72 by the interest rate, and the answer is roughly how many years it takes your money to double. At 6%, money doubles in about 12 years. At 9%, it doubles in about 8 years. At 3%, it takes about 24 years. The rule isn't exact, but it's close enough to compare options in your head during a conversation.

    The rule of 72 also works in reverse, and this is where it gets uncomfortable. If inflation runs at 4% a year, the buying power of cash sitting in a drawer halves in about 18 years. Compounding works against you just as reliably as it works for you.

    # Why starting early matters
    Let's compare two people. Maya starts investing $200 a month at age 25 and stops at 35. She contributes for 10 years, a total of $24,000. Jordan starts at 35 and invests $200 a month until 65, which is 30 years and a total of $72,000. Assume both earn 7% per year. At 65, Maya has more money than Jordan, even though Jordan contributed three times as much. In other words, Maya's ten-year head start is worth more than twenty extra years of contributions.

    That example is the whole lesson in one picture. Time is the most powerful input in the formula, because it sits in the exponent. [pause] Let's pause here and let that sink in.

    # Exercises
    Before the next lesson, try these three exercises. First, calculate what $5,000 becomes after 20 years at 4% compounded annually. Second, use the rule of 72 to estimate how long it takes to double your money at 8%. Third, look up the interest rate on your own savings account and work out how many years it would take to double. Bring your answers to the next session on Thursday at 10:00, and we'll go through them together.

    In the next lesson, we'll look at what happens when you add regular contributions, and how fees of even 1% a year can quietly eat a third of your returns over a lifetime. Thank you for your attention, and I'll see you next time.
    """)

    static let founderUpdate = Fixture(name: "founder update", markdown: """
    # Hello
    Hi everyone, and thank you for joining. [wave] It's been a big quarter, so I'm going to keep this to about ten minutes and leave plenty of time for questions. As always, I'll cover what went well, what didn't, and where we need your help.

    # Wins
    Let's start with the good news. We finished the quarter at $2.1M in annual recurring revenue, up from $1.5M at the end of Q2. That's 40% growth in a single quarter, and it's the first time we've beaten our own plan three quarters in a row. Thank you to everyone on the sales team, and especially to Lena Hoffmann, who closed the Acme Corp deal after nine months of patient work.

    We also shipped the mobile app. It's been in beta since June, and in the first six weeks after launch, 3,200 customers installed it. The reviews have been kind, mostly. One person wrote that it's the first finance app they don't dread opening, which I'm going to put on a t-shirt. [laugh]

    And we grew the team. We're now 18 people, up from 12, and we hired our first full-time designer, Tomás Ribeiro, who's already made the onboarding flow about twice as fast. I'm really proud of how the new folks have settled in, and so on and so on. I could talk about this for an hour, but I won't.

    # What didn't go well
    Now the harder part. We missed our target for self-serve signups. We planned for 1,000 a month and we landed at about 640. The honest reason is that we changed the pricing page in August, and conversion dropped by about a third. We didn't catch it for five weeks because the dashboard we use was double counting trials. That's on me. We've fixed the dashboard, rolled back the pricing page, and conversion is recovering, but we lost most of a quarter of growth from that channel.

    We also had two outages. The first one, on September 9th, lasted 47 minutes and affected about 15% of customers. The second, on October 2nd, lasted under ten minutes. Both came from the same database migration. Marcus and the infrastructure team wrote a detailed review, and we've added automatic rollbacks so a bad migration can't take the whole app down again. I don't want to make it sound smaller than it was. Customers noticed, and some of them told us so.

    And we're burning more cash than I'd like. Monthly burn is about $310,000, which gives us 22 months of runway at the current rate. That's fine, but it's not the 30 months I promised you at the start of the year. Most of the difference is hiring we pulled forward, and I think it was the right call, but I want to be upfront about it.

    # Priorities for next quarter
    So here's what we're focused on. First, self-serve. We want to get back to 1,000 signups a month by December, and we're running a weekly experiment on the trial flow until we do. Second, reliability. Our goal is 99.95% uptime, and we're hiring a second infrastructure engineer to get there. Third, the partner program. We've signed four accounting firms as pilot partners, and if the pilot works, partners could bring in a quarter of new revenue by the end of 2025.

    We're not going to raise this year. Our plan is to raise a Series A in the second half of next year, once we're past $4M in annual recurring revenue and the partner program has real numbers behind it.

    # Asks
    Here's where you can help. First, introductions to accounting firms with between 20 and 200 clients. If you know a managing partner who's frustrated with their client portal, we'd love to meet them. Second, we're hiring a head of marketing, and we'd appreciate referrals, especially people who've grown a self-serve product from one to ten million in revenue. Third, if you have experience with SOC 2 audits, we start ours in January, and I'd love thirty minutes of your time.

    That's the update. Thank you for your support, thank you for the introductions you've already made, and thank you for being patient with the long emails. I'll stop here and take questions.
    """)
}
