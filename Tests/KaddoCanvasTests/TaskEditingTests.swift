import Foundation
import XCTest
@testable import KaddoCanvas

/// Students fix mistakes in place: a task keeps its number, identity, and completion state when edited.
final class TaskEditingTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func storage() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("planner.json")
    }

    /// YYYY-MM-DD for a day relative to the planner’s clock, in the same calendar the planner uses.
    private func day(_ offset: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Calendar.current.date(byAdding: .day, value: offset, to: start)!)
    }

    @MainActor
    func testEditChangesOnlyTheNamedFieldAndSurvivesRestart() throws {
        let url = storage()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let planner = StudentPlanner(storageURL: url, now: { self.start })
        var speech = ""
        var emotion: PetEmotion?
        planner.onMessage = { speech = $0; emotion = $1 }
        planner.handle("/task Read chapter 3")
        XCTAssertTrue(speech.contains("/edit 1"), "A new task should say how to correct it")
        planner.handle("/task Essay outline")
        planner.handle("/done 2")
        let original = planner.tasks

        planner.handle("/edit 1 title Read chapter 4")
        XCTAssertEqual(planner.tasks[0].title, "Read chapter 4")
        XCTAssertEqual(emotion, .happy)
        XCTAssertTrue(speech.hasPrefix("Updated task 1: Read chapter 4"))
        planner.handle("/edit 1 due tomorrow")
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: start))
        XCTAssertEqual(planner.tasks[0].due, tomorrow)
        planner.handle("/edit 1 minutes 45m")
        XCTAssertEqual(planner.tasks[0].minutes, 45)
        planner.handle("/edit 1 subject Biology")
        XCTAssertEqual(planner.tasks[0].subject, "Biology")
        XCTAssertTrue(speech.contains("Biology") && speech.contains("45 min") && speech.contains("due "))

        // Editing a completed task keeps it completed, and nothing else moves.
        planner.handle("/edit 2 title Essay plan")
        XCTAssertTrue(planner.tasks[1].completed)
        XCTAssertEqual(planner.tasks.map(\.id), original.map(\.id))
        XCTAssertEqual(planner.tasks[1].due, original[1].due)

        planner.handle("/edit 1 due none")
        XCTAssertNil(planner.tasks[0].due)
        XCTAssertTrue(speech.contains("no due date"))
        planner.handle("/edit 1 subject none")
        XCTAssertEqual(planner.tasks[0].subject, "")

        let restored = StudentPlanner(storageURL: url, now: { self.start })
        XCTAssertEqual(restored.tasks, planner.tasks)
        XCTAssertEqual(restored.tasks.map(\.title), ["Read chapter 4", "Essay plan"])
    }

    @MainActor
    func testInvalidEditsExplainTheProblemAndChangeNothing() {
        let planner = StudentPlanner(now: { self.start })
        var speech = ""
        planner.onMessage = { text, _ in speech = text }
        planner.handle("/task Read chapter 3")
        let before = planner.tasks

        for command in ["/edit", "/edit 1", "/edit 1 due", "/edit one due tomorrow", "/edit 1 colour blue"] {
            planner.handle(command)
            XCTAssertTrue(speech.hasPrefix("Use /edit <task number>"), command)
            XCTAssertEqual(planner.tasks, before, command)
        }
        planner.handle("/edit 7 due tomorrow")
        XCTAssertTrue(speech.contains("Task 7 wasn’t found"))
        planner.handle("/edit 1 due 2026-02-30")
        XCTAssertTrue(speech.contains("couldn’t read that date"))
        planner.handle("/edit 1 due next week")
        XCTAssertTrue(speech.contains("couldn’t read that date"))
        for minutes in ["0", "721", "soon", "-5"] {
            planner.handle("/edit 1 minutes \(minutes)")
            XCTAssertTrue(speech.contains("1–720 minutes"), minutes)
        }
        XCTAssertEqual(planner.tasks, before)

        // The tool path validates every field before saving any of them.
        let result = planner.performOperation {
            planner.editTask(id: before[0].id, title: "New title", due: "someday")
        }
        XCTAssertEqual(result.status, .failure)
        XCTAssertEqual(planner.tasks, before)
        XCTAssertEqual(planner.performOperation { planner.editTask(id: UUID(), title: "Ghost") }.status, .failure)
        XCTAssertEqual(planner.performOperation { planner.editTask(id: before[0].id) }.status, .failure)
        XCTAssertEqual(planner.performOperation { planner.editTask(id: before[0].id, title: "  ") }.status, .failure)
        XCTAssertEqual(planner.tasks, before)
        let saved = planner.performOperation { planner.editTask(id: before[0].id, title: "Read chapter 5", minutes: 30) }
        XCTAssertEqual(saved.status, .success)
        XCTAssertEqual(planner.tasks[0].title, "Read chapter 5")
        XCTAssertEqual(planner.tasks[0].minutes, 30)
    }

    @MainActor
    func testEditIsListedInHelpAndSuggestions() {
        XCTAssertTrue(StudentCommand.all.contains { $0.name == "/edit" })
        let planner = StudentPlanner(now: { self.start })
        var speech = ""
        planner.onMessage = { text, _ in speech = text }
        planner.handle("/help")
        XCTAssertTrue(speech.contains("/edit"))
    }

    @MainActor
    func testTodayGroupsOpenTasksByUrgencyUsingTaskListNumbers() {
        let planner = StudentPlanner(now: { self.start })
        XCTAssertTrue(planner.todaySummary().contains("Your list is clear"))
        planner.handle("/assignment \(day(3)) Lab report")       // 1 · coming up
        planner.handle("/task Read chapter 3")                    // 2 · due today
        planner.handle("/exam \(day(-2)) Algebra")                // 3 · overdue
        planner.handle("/task Finished already")                  // 4 · completed
        planner.handle("/done 4")
        planner.handle("/task Someday")                           // 5 · no due date
        planner.handle("/edit 5 due none")
        planner.handle("/edit 2 subject Biology")

        let lines = planner.todaySummary().components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "Today · 4 open tasks · 1 overdue")
        XCTAssertEqual(lines[1], "Overdue (1)")
        XCTAssertTrue(lines[2].hasPrefix("3. Exam: Algebra · due "))
        XCTAssertEqual(lines[3], "Due today (1)")
        XCTAssertEqual(lines[4], "2. Read chapter 3 · Biology")
        XCTAssertEqual(lines[5], "Coming up (1)")
        XCTAssertTrue(lines[6].hasPrefix("1. Assignment: Lab report · due "))
        XCTAssertEqual(lines[7], "No due date (1)")
        XCTAssertEqual(lines[8], "5. Someday")
        XCTAssertFalse(lines.contains { $0.contains("Finished already") })

        // The numbers shown are the ones /done accepts.
        planner.handle("/done 3")
        XCTAssertTrue(planner.tasks[2].completed)
        XCTAssertEqual(planner.todaySummary().components(separatedBy: "\n")[0], "Today · 3 open tasks")
    }

    @MainActor
    func testTodayShowsAtMostEightTasksAndSaysHowToSeeTheRest() {
        let planner = StudentPlanner(now: { self.start })
        planner.handle("/task Only one")
        XCTAssertEqual(planner.todaySummary().components(separatedBy: "\n")[0], "Today · 1 open task")
        for number in 2...11 { planner.handle("/task Task \(number)") }
        planner.handle("/exam \(day(-1)) Overdue exam")           // 12 · must still be shown first
        let lines = planner.todaySummary().components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "Today · 12 open tasks · 1 overdue")
        XCTAssertTrue(lines[2].hasPrefix("12. Exam: Overdue exam"))
        XCTAssertEqual(lines[3], "Due today (11)")
        XCTAssertEqual(lines.filter { $0.range(of: #"^\d+\. "#, options: .regularExpression) != nil }.count, 8)
        XCTAssertEqual(lines.last, "…and 4 more. Use /tasks to see everything.")
    }

    @MainActor
    func testFirstRunGuideIsShownOnceAndNeverToReturningStudents() throws {
        let url = storage()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var time = start
        let planner = StudentPlanner(storageURL: url, now: { time })
        var speech = ""
        planner.onMessage = { text, _ in speech = text }
        XCTAssertTrue(planner.checkInIfNeeded())
        XCTAssertTrue(speech.hasPrefix("Welcome to Kaddo"))
        XCTAssertTrue(speech.contains("/plan") && speech.contains("/help") && speech.contains("AI settings"))
        XCTAssertTrue(speech.contains("What should I call you?"), "The first question still follows the guide")
        planner.handle("/reply Zoë")
        XCTAssertFalse(speech.contains("Welcome to Kaddo"))

        time = Calendar.current.date(byAdding: .day, value: 1, to: time)!
        let nextDay = StudentPlanner(storageURL: url, now: { time })
        nextDay.onMessage = { text, _ in speech = text }
        XCTAssertTrue(nextDay.checkInIfNeeded())
        XCTAssertFalse(speech.contains("Welcome to Kaddo"))

        // Someone who already has tasks is not a first-time student, even without a profile.
        var clock = start
        let existing = StudentPlanner(now: { clock })
        existing.handle("/task Read chapter 3")
        clock = start.addingTimeInterval(120) // Check-ins wait for a quiet minute after the last message.
        existing.onMessage = { text, _ in speech = text }
        XCTAssertTrue(existing.checkInIfNeeded())
        XCTAssertFalse(speech.contains("Welcome to Kaddo"))
    }

    @MainActor
    func testPlainLanguageEditsRouteOnlyWhenCompleteAndExplicit() {
        let state = PetApplicationState()
        let routes = [
            "rename task 2 to Read chapter 4": "/edit 2 title Read chapter 4",
            "Please retitle task 1 to Essay plan.": "/edit 1 title Essay plan",
            "move task 3 to tomorrow": "/edit 3 due tomorrow",
            "can you reschedule task 1 to 2027-02-01?": "/edit 1 due 2027-02-01",
            "change task 2’s due date to Today": "/edit 2 due today",
            "set task 4 deadline to tomorrow": "/edit 4 due tomorrow",
            "set task 2 to 45 minutes": "/edit 2 minutes 45",
            "change task 1 to 30 mins": "/edit 1 minutes 30"
        ]
        for (text, command) in routes {
            XCTAssertEqual(NaturalActionRouter.command(for: text, state: state), command, text)
        }
        // Vague or relative requests go to the AI instead of guessing.
        for text in ["move task 3 to next week", "rename my task", "change the task", "move task two to tomorrow"] {
            XCTAssertNil(NaturalActionRouter.command(for: text, state: state), text)
        }
        // “Make task …” always creates a task, so a title that starts with a number is never mistaken for an edit.
        XCTAssertEqual(NaturalActionRouter.command(for: "make task 2 45 minutes", state: state), "/task 2 45 minutes")
    }
}
