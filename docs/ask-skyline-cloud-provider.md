# Ask Skyline: adding a cloud model later

V1 answers with Apple's on-device `SystemLanguageModel` (`FoundationModels`). A cloud model is not implemented and this build makes no network call for Ask Skyline. The seam is already there so a later provider does not need a second grounding path.

## What stays on device

`ForecastGrounding` (in SkylineCore) is the only place that reads the blended forecast, the per-model series, and the location's `AccuracyReport`. It returns a short string. The model is told to quote that string and to say when the tool replies `INSUFFICIENT`.

Tools:

| Name | What the code computes |
| --- | --- |
| `hourlyWindow` | A few blended hours, plus a jacket line from feels-like and wind |
| `dailySummary` | Up to seven days, plus the best outdoor day when more than one day is asked |
| `rainTiming` | Which of those hours meet the rain threshold, plus 15-minute amounts in the window |
| `confidence` | The existing confidence sentence, source highs, model-high spread, and local accuracy |
| `overnightLow` | The coldest air temperature from 6 PM through 8 AM, and the hour it is reached |
| `sky` | When it is sunny, clear, or cloudy, from the hourly sky codes already in the forecast |
| `wind` | Wind speed and gusts for the asked hours |
| `snowIce` | Snow and ice timing, or that none is expected |
| `humidity` | Humidity and dew point |
| `daylight` | Sunrise and sunset |
| `uv` | The UV index, or that this forecast has none |

A question that matches none of these is not sent to the model. The reply says what Ask Skyline can answer, and does not quote a temperature from a different tool.

`ForecastContextBuilder` sends the place, local time, units, active alert names, and which tool to call. It does not send temperatures or rain chances. A future cloud request should do the same: run the tools locally, and send the model only `ForecastPromptContext` plus the tool results. Do not upload the raw `WeatherReport`.

## Provider protocol

`ForecastAssistantProvider` is the plug-in:

- `kind` is `.onDevice` or `.cloud`
- `availability()` reports whether that provider can run
- `answer` phrases one question

`OnDeviceForecastAssistant` is the only implementation. It asks the model to phrase a tool result Skyline already computed (`ForecastAnswers`). A reply that invents a number, or that comes back as a checklist, is replaced by that result's own sentence. A `CloudForecastAssistant` would conform to the same protocol, call `ForecastGrounding.call(name:arguments:snapshot:)` for each tool the remote model requests, and return the phrased text. `ForecastAnswerGuard` still rejects a number the tool text does not contain. `55` and `55.0` match, and a whole number matches a tool value that rounds to it.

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
