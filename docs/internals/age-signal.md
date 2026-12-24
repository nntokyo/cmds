# Age range and a parent's consent (iPhone app)

cmds Companion asks the system for the person's age range where the system wants that (#1263). The rules are in CmdsCore
(`AgeSignal.swift`, tests `AgeSignalTests`), the calls of Apple's DeclaredAgeRange and PermissionKit in
`iOS/Sources/Support/SystemAgeSignal.swift`. The Mac app does not ask.

## Asking

At each launch, beside everything else (`AgeSignals.start`): nothing waits for it, and nothing in the app changes with the
answer.

| The system says | Asked |
|---|---|
| required (`requiredRegulatoryFeatures`, iOS 26.4 and later) | until the person shares a range, at most once a launch; then again 30 days after each answer. Declining is no answer |
| age features apply, not whether they are required (`isEligibleForAgeFeatures`, iOS 26.2 and 26.3) | the same, but someone who declines is not asked again, unless it becomes required |
| neither, an error, or an older iOS | no |

The app gives the ages 13, 16 and 18, so an answer is one of four groups: under 13, 13–15, 16–17, 18 and over
(`AgeGroup`). A region may use ages of its own; an answer that spans several groups counts as the youngest. A range without
bounds counts as an answer without a group. An error is no answer: the next launch asks. The one exception is Apple's
`notAvailable` in reply to the question, which it also gives when the person decides not to share: that counts as declined.

The question comes as soon as the app is in front without a sheet of its own; if that takes more than ten minutes, the
next launch asks. The pairing sheet waits while the question is up (`AgeSignals.questionShown`), and comes at most a few
seconds after it is gone, also when the question never came up.

**Kept** of the question: when the person last shared a range, and that they declined where it is not known to be required
(`ageSignal` in the app's preferences, `AgeSignalStore`). **Not kept, logged or sent**, not to the Mac either: the range and
the group. The group is in memory until the app ends.

## A parent's consent to a significant change

Where the system says so, a parent agrees to a significant change of the app before a child uses what is new. No version
has declared such a change yet (`AgeSignals.significantChange` is nil): nothing is asked, kept or held back.

| State | How it comes | What is new |
|---|---|---|
| pending | the question went out, no answer yet; asked again after 30 days, as it may be lost | held back |
| approved | the parent agreed | used |
| refused | the parent declined; a later approval counts | held back |
| withdrawn | declined after approving | held back |
| none | the question could not be sent; the next launch asks | held back |

While the system cannot say whether consent is required (always on iOS 26.2 and 26.3 where age features apply), what is new
is held back unless it was approved. Answers are taken from the start of the launch, whatever questions are open. The state
is kept with the change's text (`parentalConsent`), so an answer to another change does not count.

### Before a version declares a significant change

The version sets the text the parent reads and uses what is new only while `AgeSignals.shared.consent.allowsChange`. Still
to be done then:

- the notice adults may have to get (`significantAppChangeRequiresAdultNotification`,
  `showSignificantUpdateAcknowledgment`);
- not asking for a child who first installed the app with the change in it;
- the two questions one after the other also when the app's view is made anew while the first is open;
- a view that shows what is new as soon as the answer comes (`allowsChange` is not observed);
- the state on the phone shows that a parent was asked, so that the person is a child: say so on the privacy page.

## Limits

- **Consent taken back for the whole app is not noticed.** The system then does not open the app any more, and Apple tells
  only a server of the developer's (the App Store server notification `RESCIND_CONSENT`). cmds has no server, so nothing is
  recorded or deleted then. What the app has on the phone stays until it is deleted.
- The app sees only answers the system hands it while it runs, and there is no way to ask for the state of a question.
  Before iOS 27 the system does not say whether a question went out.
- The range is what the person or a parent declared, or the system confirmed (a payment card, an identity document). The
  app takes it as it is.
- The system may answer without showing anything: it keeps an answer for a while, and in some regions gives the range by
  itself. So neither the first question nor the one after 30 days is always seen.
- What is kept belongs to the phone, not to the Apple Account: after a change of account the next question can be up to 30
  days away.
- Which regions count is the system's to say.

## Trying it

`-mock` never asks. On a device with a development build, a sandbox account has the settings: Settings › Developer › Sandbox
Apple Account › the account › Manage › Age Assurance.
