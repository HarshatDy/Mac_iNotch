import XCTest
@testable import Notcheee

/// Natural-language reminders. "Now" is fixed: Wednesday 14 January 2026, 10:00.
final class ReminderParserTests: XCTestCase {
    private let cal = Calendar.current
    private var now: Date { date(14, 10) }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 1) -> Date {
        cal.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private func check(_ input: String, _ title: String, _ due: Date?, _ rule: RepeatRule? = nil,
                       file: StaticString = #filePath, line: UInt = #line) {
        let p = ReminderParser.parse(input, now: now)
        XCTAssertEqual(p.title, title, "title of “\(input)”", file: file, line: line)
        XCTAssertEqual(p.due, due, "due of “\(input)”", file: file, line: line)
        XCTAssertEqual(p.repeatRule, rule, "repeat of “\(input)”", file: file, line: line)
    }

    func testREADMEExamples() {
        check("Drink water 5pm", "Drink water", date(14, 17))
        check("Pay fees in 40 min", "Pay fees", date(14, 10, 40))
        check("Submit report on friday at 10:30am", "Submit report", date(16, 10, 30))
        check("Stand up every day 11am", "Stand up", date(14, 11), .daily)
        check("Gym every monday 7pm", "Gym", date(19, 19), .weekly)
        check("Standup weekdays 9:30am", "Standup", date(15, 9, 30), .weekdays)
        check("Pay rent monthly", "Pay rent", date(15, 9), .monthly)
        check("Call mom 6pm", "Call mom", date(14, 18))
    }

    func testDaysAndTimes() {
        check("call bob in 2 hours", "Call bob", date(14, 12))
        check("call bob tomorrow", "Call bob", date(15, 9))
        check("call bob tonight", "Call bob", date(14, 20))
        check("call bob tomorrow at 3", "Call bob", date(15, 15))
        check("lunch 12pm", "Lunch", date(14, 12))
        check("backup 12am", "Backup", date(15, 0))
        check("review 14:45", "Review", date(14, 14, 45))
        check("call bob wednesday", "Call bob", date(21, 9))   // same weekday means next week
    }

    func testTimeAlreadyPassedMovesToTomorrow() {
        check("standup 9am", "Standup", date(15, 9))
    }

    func testPlainThoughtHasNoDueDate() {
        check("buy milk", "Buy milk", nil)
        check("read chapter 5", "Read chapter 5", nil)
    }

    func testOddInputDoesNotCrash() {
        for s in ["", " ", "5pm", "every", "in 99999999999999999999 min", "at 99:99", "🎧 6pm", "\n\t",
                  String(repeating: "every day at 5pm ", count: 200)] {
            _ = ReminderParser.parse(s, now: now)
        }
    }

    func testRepeatSkipsMissedOccurrences() {
        XCTAssertEqual(RepeatRule.daily.next(after: date(1, 8), now: now), date(15, 8))
        XCTAssertEqual(RepeatRule.weekly.next(after: date(5, 8), now: now), date(19, 8))
        XCTAssertEqual(RepeatRule.monthly.next(after: date(10, 8), now: now), date(10, 8, month: 2))
    }

    func testWeekdaysSkipsWeekend() {
        XCTAssertEqual(RepeatRule.weekdays.step(date(16, 9)), date(19, 9))   // Friday → Monday
    }

    func testCountdowns() {
        XCTAssertEqual(Fmt.countdown(date(14, 10, 40), now), "in 40 min")
        XCTAssertEqual(Fmt.countdown(date(14, 13, 15), now), "in 3 hr 15 min")
        XCTAssertEqual(Fmt.countdown(date(14, 9), now), "now")
        XCTAssertEqual(Fmt.shortCountdown(date(14, 13), now), "3h")
        XCTAssertEqual(Fmt.mmss(1500), "25:00")
        XCTAssertEqual(Fmt.mmss(-5), "00:00")
    }
}
