# Ask Skyline: adding a cloud model later

Ask Skyline writes its own answers from the forecast. Apple's on-device `SystemLanguageModel` (`FoundationModels`) only helps it read a question its rules don't know. A cloud model is not implemented, and this build makes no network call for Ask Skyline. The seam is already there, so a later provider does not need a second set of answers.

## How a question is answered

1. `AskQuestion` turns the typed question into plain words and the time it is about ("rain sat 5ish" is rain, Saturday around 5 PM).
2. `ForecastReplies` answers from the blended forecast. Its rules are tried in order: the danger check (`danger()`), safety questions, the few topics that a word or two settles (`settledByWords()`: a definition, pollen, salted roads, how sure the forecast is), then everything else. `ForecastVoice` finds the rain, wind, and sky they talk about.
3. With no forecast to answer from, `withoutForecast()` says what's missing.
4. Only a question none of those settle goes to the model. The model gets the question and fills in `AskReading`: whether it is a plan, how much warmth it needs, and whether wind, clouds, or the dark matter. `ForecastReplies` then writes the answer from that.

The model never sees the forecast and never writes a word of the answer, so it has no numbers to get wrong. If it fails, or takes longer than 8 seconds, Skyline's own answer is shown.

## Provider protocol

`ForecastAssistantProvider` is the plug-in:

- `kind` is `.onDevice` or `.cloud`
- `availability()` reports whether that provider can run
- `read` works out what one question needs from the weather

`OnDeviceForecastAssistant` is the only implementation. A `CloudForecastAssistant` would conform to the same protocol, send the question with `AskReading.instructions`, and return an `AskReading`. It should send nothing else: no `WeatherReport`, no place, and no temperatures.

## How the app picks

`ForecastAssistantRouter` orders providers from `ForecastAssistantPreference`:

- `automatic` (the default): on-device if it is available, otherwise cloud
- `onDevice`: on-device only, no cloud fallback
- `cloud`: cloud first, then on-device if the cloud provider is unavailable

The preference is read from UserDefaults key `askSkyline.provider.v1` (`automatic`, `onDevice`, or `cloud`). V1 never writes that key. It is not `savedLocations.v1` and it is not part of the iCloud sync document. The share build registers only the on-device provider, so `automatic` cannot select a cloud model until one is added to `AskSkylineAvailabilityReader.providers()`.

`ForecastAssistantGate` hides Ask Skyline when the Mac or OS cannot run the model, and shows one sentence when Apple Intelligence is off or the model is still downloading. An unavailable provider must not crash the rest of the app. `FoundationModels` is weak-linked for that reason.

## Where a cloud key would live

Not in the repo, not in UserDefaults, and not in `sync.json`.

- Keychain service `com.briangage.Skyline`
- Account `askSkyline.cloudAPIKey.v1`
- `kSecAttrAccessible` = after first unlock, this device only
- Do not set the iCloud Keychain synchronizable attribute

Settings would be the only place that writes the item, after the user pastes their own key. The cloud provider's `availability()` returns `.notConfigured` when the item is missing, which the router already treats as "try the next provider." The key must not be logged or copied into a prompt.
