#if DEBUG
import ScriptKit

/// A sales call in cards and a set of pinned cards, for screenshots and the self-test.
enum DemoScripts {
    static let call = Script(title: "Discovery call with Northwind", layout: .cards, body: """
    # Opening

    Thanks for making the time today. I would like to spend most of this call on how your team prepares for calls now, then show you the parts of Eyeline that fit.

    # How they prepare today

    [Let them talk. Note the tools they name.]

    Walk me through the last important call you ran. Where did the notes live, and where were your eyes while you spoke?

    # What breaks

    When a call goes off script, who notices first, you or the customer? How long does it take you to find your place again?

    # Demo

    Let me share my screen. This is a real script, and I am reading it right now while looking straight at you.

    # Trial and rollout

    Most teams start with two or three people for the trial, then roll out to everyone who runs customer calls.

    # Next steps

    I will send a short summary and the trial link today. Can we put thirty minutes on the calendar next week to hear how it went?
    """)

    static let pinned = Script(title: "Pinned cards", layout: .cards, isPinnedCards: true, body: """
    # Pricing

    Eyeline is a one-time purchase of thirty-nine dollars, with a fourteen-day trial. Teams of five or more get twenty percent off.

    # Security questions

    Audio is processed on your Mac and never leaves it. Nothing is uploaded, and there is no account to create.

    # Case study: Contoso

    Contoso's sales team cut their call preparation in half in the first month, and their reps say they finally look at the customer.
    """)
}
#endif
