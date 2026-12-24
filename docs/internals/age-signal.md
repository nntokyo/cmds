# Age range and a parent's consent (iPhone app)

cmds Companion asks the system for the person's age range where the system says that is required (#1263). The rules are in
CmdsCore (`AgeSignal.swift`, tests `AgeSignalTests`), the calls of Apple's DeclaredAgeRange and PermissionKit in
`iOS/Sources/Support/SystemAgeSignal.swift`. The Mac app does not ask; whether it has to is undecided.

## Asking

At each launch, beside everything else (`AgeSignals.run`): nothing waits for it, and nothing in the app changes with the
answer.

| The system says | Asked |
|---|---|
| required (`requiredRegulatoryFeatures`, iOS 26.4) | until there is an answer, at most once a launch; then again 30 days after each answer. Declining is no answer |
| age features apply, not whether they are required (`isEligibleForAgeFeatures`, iOS 26.2 and 26.3) | the same, but someone who declines is not asked again unless it becomes required |
| neither, an error, or an older iOS | no |

The question is for the ages 13, 16 and 18, so an answer is one of four groups: under 13, 13–15, 16–17, 18 and over
(`AgeGroup`). An answer that spans several counts as the youngest. An error is no answer: the next launch asks.

**Kept**: when the person last answered, and that they declined where it is not required (`ageSignal` in the app's
preferences). **Not kept, logged or sent**, not to the Mac either: the range and the group. The group is in memory until
the app ends.

## A parent's consent to a significant change

Where the law asks for it, a parent agrees to a significant change of the app before a child uses what is new. No version
has declared such a change yet (`AgeSignals.significantChange` is nil): nothing is asked or held back. A version that has
one sets the text the parent reads, and uses what is new only while `AgeSignals.consent.allowsChange`.

| State | How it comes | What is new |
|---|---|---|
| pending | the question was sent, no answer yet; not sent again | held back |
| approved | the parent agreed | used |
| refused | the parent declined; a later approval counts | held back |
| withdrawn | declined after approving | held back |
| not known | the system could not say whether consent is required, or the question could not be sent (the next launch sends it) | held back |

The state is kept with the change's text (`parentalConsent`); an answer to another change does not count. Whether a change
is a significant one is a decision for each version, not one the app makes.

## Limits

- **Consent taken back for the whole app is not noticed.** The system then does not open the app any more, and Apple tells
  only a server of the developer's (the App Store server notification `RESCIND_CONSENT`). cmds has no server, so nothing is
  recorded or deleted then. What the app has on the phone stays until it is deleted.
- The app sees only answers the system hands it while it runs, and there is no way to ask for the state of a question. An
  answer the system never delivers leaves the change pending.
- The range is what the person, or the parent for a child in a family group, declared. The app does not check it.
- The system keeps an answer for itself and may give it again without showing anything, so asking after 30 days does not
  always show the question.
- Which regions count is the system's to say. A region Apple adds works without a new version.

## Trying it

`-mock` never asks. On a device with a development build: Settings › Developer › Sandbox Apple Account › Age Assurance
sets the region and the age, and Revoke App Consent takes the consent back.
