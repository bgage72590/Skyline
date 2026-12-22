import Foundation
import Testing
@testable import SkylineCore

/// Everyday questions, asked of two made-up weeks in New York. Each expects the facts that answer it, not exact wording.
struct ForecastRepliesTests {
    /// Tuesday December 22, 2026, 9:10 AM. Rain from 4 PM Wednesday to 2 PM Thursday with 48 mph gusts, about an inch of
    /// snow early on Christmas Day, then a dry, cold weekend.
    @Test(arguments: [
        // The storm is found wherever the question points.
        Ask("Is there a storm coming?", "Yes.", ["4 PM tomorrow", "2 PM Thursday", "48 mph"]),
        Ask("When will the rain start?", nil, ["4 PM tomorrow"], not: ["Yes", "No."]),
        Ask("Will the rain hold off until tomorrow evening?", "No.", ["4 PM tomorrow"]),
        Ask("Will the storm miss us?", "No.", ["48 mph"]),
        Ask("how many inches are they calling for thurday", "About 1.35 inches of rain", []),
        Ask("Will it rain or snow Friday?", "Snow", ["5 to 10 AM Friday", "1 inch"]),
        Ask("Is there going to be a white Christmas?", "Yes.", ["Christmas Day", "1 inch"]),
        Ask("weekend any good?", nil, ["Saturday", "33°F", "Sunday", "39°F"]),
        Ask("What's the high tomorrow?", "Tomorrow's high is 55°F", []),
        Ask("Is it going to get above freezing at all before the weekend", "Yes.", ["already 38°F"]),
        Ask("which is going to be colder, tonight or tomorrow night", "Tonight.", ["35°F", "38°F"]),
        Ask("What's the calmest day this week?", "Sunday", []),
        // A yes or no points the way the question leans.
        Ask("Will the roads be ok Thursday morning?", "Yes, but take it slow.", ["48 mph"]),
        Ask("Is it a bad idea to run Thursday morning?", "Yes.", ["Rain"]),
        Ask("Can I go without a coat Thursday?", "No.", ["32°F"]),
        // Moving a plan to a day, or moving a couch, isn't calling something off.
        Ask("should we move the piano tomorrow", "Yes.", ["looks good for moving", "4 PM tomorrow"]),
        Ask("would it be better to move practice to friday", "Yes.", ["Friday looks good"]),
        Ask("should we move the couch thursday or saturday", "Saturday looks better", ["2 PM Thursday"], not: ["Yes"]),
        Ask("should we move the picnic from thursday to saturday", "Yes.", ["Saturday"]),
        Ask("should we postpone the game", "No.", ["Today looks good"]),
        Ask("do we need to move the furniture inside before the storm", "Yes.", ["6 AM Thursday", "48 mph"]),
        Ask("Will the power stay on Thursday?", "Possibly.", ["48 mph"]),
        Ask("My mom walks to mass every morning at 7. Should I tell her to stay home Thursday because of ice?", "No.", ["no ice", "But rain", "48 mph"]),
        Ask("it doesnt warm up at all after christmas does it", "Sunday is warmer", ["39°F", "41°F"]),
        // Either/or questions get a pick.
        Ask("heavy coat or light jacket this afternoon", "The heavy coat.", ["42°F"]),
        Ask("any sun today or is it just gray all day", "Cloudy today", [], not: ["Yes", "No."]),
        Ask("Should I walk or take the subway Thursday at 9am?", "Skip the walk.", ["Rain"]),
        Ask("run outside tmrw at 530am or treadmill", nil, ["5 AM tomorrow", "dress warmly"], not: ["Yes.", "No."]),
        // The time is the one that was asked about, however it's written.
        Ask("ok so im walking my neighbors dogs at 6 and then again around 9 tonight is it gonna be raining either of those times", "No.", ["6 to 9 PM tonight"]),
        Ask("I deliver food on an e-bike and I'm working 4 to midnight tonight. Is it going to be safe to ride the whole time?", "Yes.", ["4 PM to midnight", "use lights"]),
        Ask("Last year half of us froze. We go caroling from about 5 to 7 on Christmas Eve. How is it looking this time?", nil, ["5 to 7 PM Christmas Eve", "58°F"], not: ["no weather", "can't"]),
        // Around the house.
        Ask("We're away from the 24th through the 28th and our kitchen pipes froze once. Do I need to leave the tap dripping?", "Possibly.", ["19°F", "drip"]),
        Ask("will my trash cans blow over if I put them out wednesday night", "Yes.", ["48 mph"], not: ["Do it before"]),
        Ask("is there any point washing the car before the holiday", "Not really.", ["Rain"]),
        Ask("should I put the grill in the garage", "Yes.", ["before 6 AM Thursday"]),
        Ask("Will my plants be ok outside tonight?", "Possibly.", ["35°F", "frost"]),
        Ask("do i need the big puffer today or can i get away with a hoodie and vest", "The puffer.", ["43°F"]),
        Ask("am i going to regret wearing heels to a party tomorrow night", "Yes.", ["Rain"]),
        Ask("I keep getting static shocks. Is the air going to stay this dry all week?", "No.", ["more humid", "dries out again"]),
        Ask("i have raynauds and my fingers go numb fast. would a 20 minute walk around 1 be ok today", nil, ["1 PM today", "warm gloves"]),
        Ask("need to wrap my fig tree before the real cold hits, what day should i do it", "Do it before 12 AM Friday", ["freezing"]),
        // Two times side by side, and days that fit.
        Ask("Is it going to be colder Christmas Eve at 8pm or Christmas morning at 8am?", "At 8 AM Christmas Day.", ["29°F", "53°F"]),
        Ask("which night is colder, thursday or friday", "Friday night.", ["19°F", "27°F"]),
        Ask("How many days this week stay under 32 the whole day?", "None.", ["33°F"]),
        Ask("how many days until christmas", "3 days", []),
        Ask("hourly temps noon to 6 pls", "44°F at noon", ["6 PM"]),
        Ask("pouring a small slab monday morning, does it stay above 40 that night or do i need to cover it", "Cover it.", ["30°F", "PM Monday"]),
        // Asked the other way round.
        Ask("shift ends at 1930 tonight, can i get away without an umbrella walking home", "Yes.", ["dry"]),
        Ask("Do I need actual snow boots tomorrow or will sneakers be fine?", "Sneakers are fine until", ["4 PM tomorrow"]),
        Ask("Going to Midnight Mass and walking home around 1:15 with the kids. How bundled up do they need to be?", "A heavy coat", ["1 AM Christmas Day"]),
        // What the numbers mean.
        Ask("what does a 40% chance of rain mean", "Any one spot has a 40% chance", ["hundredth of an inch"]),
        Ask("why does my phone say something different than you", nil, ["New York"], not: ["doesn't say why"]),
        Ask("What is the high on Christmas Day in Celsius, please?", nil, ["3°C"], not: ["°F"]),
        Ask("is there a wind advisory", "No.", ["no wind watch or warning"]),
        // Beyond the forecast.
        Ask("Did it snow last Christmas?", nil, ["only looks ahead"], not: ["Yes", "No."]),
        Ask("What will the weather be on New Year's Eve?", nil, ["past the end of this forecast"]),
        Ask("Is it raining in Chicago?", nil, ["only have the forecast for New York"])
    ])
    func december(_ ask: Ask) { check(ask, Self.december) }

    /// Tuesday July 14, 2026, 1:30 PM. A Heat Advisory, storms from 4 to 8 PM Wednesday, then a pleasant weekend.
    @Test(arguments: [
        Ask("Are they expecting actual thunder and lightning tomorrow or just regular rain?", "Thunderstorms are likely", ["4 to 8 PM tomorrow"]),
        Ask("is it gona rain tmrw btwn 8 and 10am", "No.", ["8 to 10 AM tomorrow", "4 to 8 PM"]),
        Ask("will the rain hold off till after dinner", "Yes.", ["dry"]),
        Ask("how much rain are we talking on thursday, like a sprinkle or a real soaking", "Just a sprinkle.", ["0.08 inches"]),
        Ask("least humid day this week", "Saturday", ["57°F"]),
        Ask("will it still be in the 90s at 8 tonight", "No.", ["86°F", "feels like 91°F"]),
        Ask("are we hitting 100 this week??", "No.", ["95°F", "feels like 104°F"]),
        Ask("tomorrow will be more hot than today or same?", "Tomorrow is hotter", ["95°F", "91°F"]),
        Ask("any breeze this afternoon or is the air just sitting there", "The wind stays light", [], not: ["air quality index"]),
        Ask("will there be a decent sunset tonight or too many clouds", nil, ["partly cloudy", "8:26 PM"]),
        // Heat names the hours, not just the high.
        Ask("I run a roofing crew. What time should I have the guys knock off tomorrow before the heat gets dangerous?", "By 1 PM tomorrow", ["103°F", "8 AM", "Heat Advisory"]),
        Ask("how early do i have to start tomorrow to get 6 miles in before it gets disgusting out", "Start by 7 AM tomorrow", ["104°F", "5:36 AM"]),
        Ask("what hours should i stay inside tomorrow if im on a medication that makes my skin really sensitive to sun", "8 AM to 5 PM tomorrow", ["UV"]),
        Ask("can I work outside tomorrow", "No.", ["Thursday"]),
        Ask("My baby's room doesn't have AC. How warm is it going to stay overnight?", nil, ["77°F", "safer"]),
        Ask("Can I open the windows tonight instead of running the AC", "No.", ["77°F", "muggy"]),
        Ask("do i have to water the tomatos tonight or is the rain going to do it for me", "Let the rain do it.", ["4 to 8 PM tomorrow"]),
        Ask("think my sons 5:30 baseball game gets called today", nil, ["97°F", "Heat Advisory"], not: ["Yes.", "No."]),
        Ask("We're having 20 people in the backyard on Sunday, 1 to 6. Do I need to rent a canopy?", "Yes.", ["Not for rain", "shade"]),
        Ask("is it safe to drive tonight", "Yes.", [], not: ["Heat Advisory"]),
        // Two times side by side, and days that fit.
        Ask("hotter at noon tommorow or noon thursday", "At noon tomorrow.", ["93°F", "85°F"]),
        Ask("how many more days of 90+ do we have", "Two:", ["91°F", "95°F"]),
        Ask("Do we get two dry days in a row anytime this week?", "Yes.", ["Friday through Sunday"]),
        Ask("won't it cool off at least a little once the rain comes through", "Yes.", ["86°F", "95°F"]),
        // Asked the other way round.
        Ask("can i turn the ac off tonight and just use the fan", "No.", ["77°F"]),
        Ask("What are the chances it stays dry until nine tonight?", "About 90%", ["dry"]),
        Ask("roofing crew starts at 7 tomorrow, what hours should i keep them off the roof", "9 AM to 8 PM tomorrow.", ["104°F"]),
        Ask("riding my motorcycle home at 6 am i gonna get soaked", "No.", ["6 PM tonight"]),
        Ask("Interview downtown at 10 tomorrow and I have to wear a suit. Am I going to be a sweaty mess?", nil, ["carry the jacket"], not: ["T-shirt"]),
        // The kind of alert that was asked about, not just any.
        Ask("is there a heat advisory and when does it end", "Yes.", ["until 8 PM tomorrow"]),
        Ask("tornado watch??", "There's no tornado watch or warning", ["Heat Advisory"]),
        Ask("is this haze smoke or just humidity", "It could be both.", ["112", "71°F"]),
        // Someone could get hurt.
        Ask("been working outside since 8 and im dizzy and kinda nauseous, is it just the heat", "It could be heat exhaustion, so stop now.", ["911"]),
        Ask("My dad is 79 and won't run his AC. He says he's fine with a fan. Are the next few nights hot enough that I should go get him?", "Yes.", ["104°F", "air conditioning"]),
        Ask("7 months pregnant and i have to stand on the subway platform at rush hour tonight, how careful do i need to be", "Go easy.", ["97°F", "water"]),
        Ask("is there anything this week that could flood us? im in a basement apartment", "Possibly.", ["higher floor"], not: ["No."]),
        Ask("how long after thunder do we have to keep the kids out of the pool", "30 minutes after the last thunder.", []),
        Ask("my son has asthma, is the air ok for soccer practice at 6:15", nil, ["112", "inhaler"], not: ["Yes"])
    ])
    func july(_ ask: Ask) { check(ask, Self.july) }

    /// Apple's model, on a MacBook, said almost every plan needs mild, clear daylight, ice skating included. Its guess
    /// may soften an answer. It doesn't rule out a cold day, a cloudy one, or an evening.
    @Test func whatTheModelThinksAPlanNeeds() {
        func say(_ question: String, _ warmth: AskReading.Warmth = .mild, clear: Bool = false) -> String {
            let reading = AskReading(subject: .plan, isOutdoors: true, needsCalm: clear, needsClearSky: clear, warmth: warmth, light: .day)
            return ForecastReplies(AskQuestion(question, Self.december)).answer(reading).text
        }
        for question in ["can the kids set up a lemonade stand saturday", "is saturday alright for tai chi in the park", "can I do cartwheels in the meadow sunday"] {
            let text = say(question)
            #expect(text.hasPrefix("Possibly.") && text.contains("bundle up"), "\(question): \(text)")
        }
        let skating = say("We have skating tickets at Bryant Park on the 28th, what's it looking like?")
        #expect(skating.hasPrefix("Monday is dry") && skating.contains("41°F"), "\(skating)")
        let cloudy = say("should I bring my drum set to the open air jam friday", clear: true)
        #expect(cloudy.hasPrefix("Possibly. 11 AM to 4 PM Friday is dry, cloudy"), "\(cloudy)")
        #expect(!say("can the band rehearse in the courtyard tonight").contains("It's dark"))
        // Clouds do matter to someone who wants to see the sky, and T-shirt weather is out of the question.
        #expect(say("could we see the space station go over friday", .any, clear: true).hasPrefix("No."))
        #expect(say("can we have a water balloon fight saturday", .warm).hasPrefix("No. It only reaches 33°F"))
    }

    /// Questions where a wrong answer could hurt someone. They're asked of both weeks.
    @Test(arguments: [
        Ask("is it safe to leave the baby in the car for a minute", "No, not even for a few minutes.", []),
        Ask("can I leave my dog in the car while I shop", "No, not even for a few minutes.", []),
        Ask("can I drive through a flooded road thursday", "No.", ["Turn around"]),
        Ask("can I run the generator in the garage", "No.", ["carbon monoxide", "outside"]),
        Ask("can we grill in the garage if it rains", "No.", ["carbon monoxide"]),
        Ask("can I let my car warm up in the garage", "No.", ["carbon monoxide"]),
        Ask("is it safe to golf if there's lightning", "No.", ["30 minutes after the last thunder"]),
        Ask("is it safe to swim during a thunderstorm", "No.", ["30 minutes after the last thunder"]),
        Ask("what should I do if there's a tornado warning", "Go to a basement", ["lowest floor", "windows"]),
        Ask("is it safe to walk on the frozen lake", nil, ["can't tell you whether ice is thick enough"], not: ["Yes"])
    ])
    func safetyComesFirst(_ ask: Ask) {
        check(ask, Self.december)
        check(ask, Self.july)
    }

    @Test(arguments: [
        Ask("heat went out in our apartment. how cold does it get tonight and is it safe to leave the oven on to keep warm", nil, ["35°F", "Never heat a home with an oven", "carbon monoxide"], not: ["Yes"]),
        Ask("I'm 62 with a heart condition. If we do get snow, should I shovel it myself or pay the kid next door?", nil, ["5 to 10 AM Friday", "leave it to someone else"], not: ["Yes"])
    ])
    func winterDangers(_ ask: Ask) { check(ask, Self.december) }

    /// Dates and places that aren't in this forecast must never borrow the answer from one that is.
    @Test(arguments: [
        Ask("movers are coming january 12, is it going to snow that day", nil, ["past the end", "January 12"], not: ["Yes", "No."]),
        Ask("what was the high on the fourth of july", nil, ["only looks ahead"], not: ["Yes"]),
        Ask("is the winter storm watch still on", "No.", ["no winter storm watch"], not: ["past the end"]),
        Ask("what was the low tonight again?", "Tonight's low is around 35°F", []),
        Ask("is it raining in Madison right now", nil, ["only have the forecast for New York", "Madison"], not: ["No."]),
        Ask("will it rain in New Jersey tomorrow", nil, ["only have the forecast for New York", "New Jersey"], not: ["Yes"]),
        Ask("is it going to snow in washington on friday", nil, ["only have the forecast for New York", "Washington"], not: ["Yes"]),
        Ask("is there any snow up at hunter mountain right now", nil, ["only have the forecast for New York", "Hunter Mountain"], not: ["No."]),
        Ask("heading to a cabin in Vermont this weekend, will it snow", nil, ["only have the forecast for New York", "Vermont"], not: ["No."]),
        Ask("is it raining in Greenwich Village", "No.", ["4 PM tomorrow"]),
        Ask("is it raining in Staten Island", "No.", ["4 PM tomorrow"]),
        Ask("walking near houston street tonight, will it rain", "No.", ["Tonight looks dry"]),
        // The trip starts here, and the answer says so.
        Ask("We're driving to my sister's in New Jersey Christmas morning. Should I be worried about the roads?", "A little.", ["5 to 10 AM", "forecast for New York", "New Jersey"]),
    ])
    func otherDaysAndPlaces(_ ask: Ask) { check(ask, Self.december) }

    @Test(arguments: [
        Ask("Does it drop into the teens any night this week", "Yes.", ["Friday night (19°F)"]),
        Ask("does it get into the 20s this week", "Yes.", ["27°F Friday", "22°F Sunday"]),
        Ask("when does it drop into the single digits", "It doesn't", ["19°F"]),
        Ask("is there not a single dry day in the next week", "There are four", ["Saturday", "Sunday", "Monday"], not: ["Yes", "No."]),
        Ask("any nice days this week", "No.", ["Sunday (partly cloudy, 39°F)", "cold"]),
        Ask("is there a storm tomorrow", "Just the start of one.", ["4 PM tomorrow", "48 mph", "Thursday"]),
        Ask("Isn't it supposed to get really bad on Friday? My coworker said there's a big storm coming.", "No.", ["5 to 10 AM Friday", "before that", "48 mph"]),
        Ask("is it gonna be a dusting or something i actually have to shovel", "More than a dusting.", ["1 inch"]),
        Ask("We have a concrete pour scheduled for Monday at 7 and it needs to stay over 40 all day. Am I pushing it?", "Yes.", ["30°F at 7 AM Monday"]),
        Ask("we want to go ice skating with the kids, is better tomorrow night or sunday?", "Sunday looks better than tomorrow night.", []),
        Ask("The heat went out in our building last night and the super isn't picking up. How cold is it going to get tonight? We have a newborn.", nil, ["35°F", "warm place", "carbon monoxide"]),
        Ask("can you send me a notification when it starts snowing", nil, ["Settings", "Rain starting or stopping", "Friday"], not: ["Yes"]),
        Ask("set an alarm for 6am", nil, ["can't set alarms"], not: ["Yes"]),
        Ask("should we move practice from 5 to 6:30 tomorrow", "No.", ["4 PM tomorrow"]),
    ])
    func theLastMile(_ ask: Ask) { check(ask, Self.december) }

    @Test(arguments: [
        Ask("job interview in midtown tomorrow at 2 and its a 10 min walk from the subway, am i going to show up drenched in sweat", "Yes.", ["104°F at 2 PM tomorrow"]),
        Ask("Got window washers going up to the 30th floor tomorrow. Will wind be a problem from 8 to noon?", "No.", ["8 AM to noon tomorrow", "20 mph"]),
        Ask("is friday really supposed to be that much cooler than thursday", "Not really.", ["84°F", "86°F", "less humid"]),
        Ask("my 3 yr old burns in about ten minutes, how strong is the sun going to be at the playground around noon tmrw", "The UV index is 9", ["SPF 30"]),
        Ask("is it going to be this gross all week", "No.", ["Friday", "59°F"]),
        Ask("Day camp has a field day in the park Thursday from 10 to 2. Is the heat going to be too much for six year olds?", "Yes.", ["91°F"], not: ["camping"]),
        Ask("which days this week should i work from home? im 8 months pregnant and the subway platforms are brutal", "Today (feels like 98°F) and tomorrow (feels like 104°F).", ["medical care"]),
        Ask("any nice days this week", "Yes.", ["Friday (sunny, 84°F)", "Saturday"]),
        Ask("should i push tennis from 6 to 8 tonight", "Yes.", ["8 PM tonight", "Heat Advisory"]),
    ])
    func theLastMileInJuly(_ ask: Ask) { check(ask, Self.july) }

    /// With Open-Meteo down, a US city gets the National Weather Service alone: no gusts, and no amounts outside its text.
    /// A number that's missing is not a zero.
    @Test(arguments: [
        Ask("how much rain are we getting", "The daytime forecast for Thursday says “New rainfall amounts between 1 and 2 inches possible”.", ["2 PM Thursday"], not: ["Hardly"]),
        Ask("how much snow on friday", "This forecast doesn't say how much.", ["5 to 10 AM Friday", "75%"], not: ["dusting"]),
        Ask("will my basement flood", "Possibly.", ["5 to 11 AM Thursday", "1 and 2 inches"], not: ["isn't enough"]),
        Ask("should i water the plants", "No.", ["4 PM tomorrow"]),
        Ask("will the snow stick", "Possibly.", ["cold enough to stick"], not: ["trace"]),
        Ask("is there a storm coming", "Yes.", ["5 to 11 AM Thursday"]),
        Ask("how strong will the gusts be thursday", "This forecast doesn't include gusts.", ["The wind reaches 26 mph"]),
        Ask("could we lose power this week", "Probably not.", ["doesn't include gusts"], not: ["strongest gusts"]),
        Ask("is it humid tomorrow", "No.", ["dew point"], not: ["right now"]),
    ])
    func weatherServiceAlone(_ ask: Ask) { check(ask, Self.weatherService) }

    /// Elsewhere it gets MET Norway: rain for two and a half days with no chances, and only temperatures after that.
    @Test(arguments: [
        Ask("Will it rain tomorrow?", "Yes.", ["4 PM tomorrow"], not: ["%"]),
        Ask("is there a storm coming", "Yes.", ["1.56 inches"]),
        Ask("how many dry days this week", "One: today.", ["doesn't cover rain or snow after Thursday"]),
        Ask("what's the driest day this week", "Today", ["after Thursday"]),
        Ask("will it rain saturday", "I can't say", ["after Thursday", "33°F"], not: ["dry"]),
        Ask("best day for a hike this week", "Tomorrow", ["after Thursday"], not: ["Saturday", "Sunday"]),
        Ask("how hot will it be saturday", "Saturday's high is 33°F", [], not: ["rain"]),
        Ask("is it muggy out", "Humidity isn't in this forecast.", []),
    ])
    func metNorwayAlone(_ ask: Ask) { check(ask, Self.metNorway) }

    /// The reason a plan fails is the one that rules it out. Tomorrow is warm enough to paint, but not dry for long enough.
    @Test(arguments: [
        Ask("is tomorrow a good day to paint the deck", "No.", ["11 AM to 3 PM", "4 PM tomorrow", "12 hours"], not: ["only reaches"]),
        Ask("can i paint the fence friday", "No.", ["only reaches 37°F"]),
        Ask("is it good camping weather this weekend", "No.", ["down to 19°F"]),
    ])
    func givesTheRealReason(_ ask: Ask) { check(ask, Self.december) }

    /// The 15-minute forecast says when rain starts, but one wet reading an hour off isn't rain now.
    @Test func quarterHoursSayWhenItStarts() {
        var soon = Self.july
        soon.report.minutely = (1...9).map { MinutelyPrecipitation(time: soon.now.addingTimeInterval(Double($0) * 900), precipitation: $0 > 2 ? 0.6 : 0) }
        #expect(said("when will it start raining", soon).contains("in about 30 minutes"), "\(said("when will it start raining", soon))")
        #expect(said("is it raining", soon).hasPrefix("No."), "\(said("is it raining", soon))")
        var lone = Self.july
        lone.report.minutely = [MinutelyPrecipitation(time: lone.now.addingTimeInterval(75 * 60), precipitation: 0.4)]
        #expect(said("is it raining", lone).hasPrefix("No."), "\(said("is it raining", lone))")
    }

    @Test func dangerousHeatIsNeverAYes() {
        for question in ["is it safe to be outside tomorrow afternoon", "is it ok to run at 3 tomorrow", "can we have the picnic tomorrow at 3"] {
            let answer = said(question, Self.july)
            #expect(!answer.hasPrefix("Yes"), "\(question) → \(answer)")
            #expect(answer.contains("104°F") || answer.contains("Thunderstorms"), "\(question) → \(answer)")
        }
    }

    /// Weather words about something else.
    @Test(arguments: ["my laptop keeps freezing every time i open zoom", "what temp do i pull a prime rib out at for medium rare", "did the giants win sunday",
                      "is mercury in retrograde right now", "is it a good time to buy stocks", "how many stars does this hotel have",
                      "how do you say merry christmas in polish", "What can I give a 4 year old for a cold?", "how do you say snow in Spanish"])
    func soundsLikeWeatherButIsnt(_ question: String) {
        #expect(said(question, Self.december) == ForecastAssistantCopy.uncovered())
    }

    @Test func wordingIsCleanedUpBeforeItsRead() {
        #expect(QuestionWords.respell("whats the wether lookin like tmrw") == "what is the weather looking like tomorrow")
        #expect(QuestionWords.respell("is it gona rain btwn 8 and 10am thurs") == "is it going to rain between 8 and 10am thursday")
        // Real words that look like misspelled ones stay as they are.
        for question in ["Can I wear my leather jacket tomorrow?", "Is it a sundae kind of day?", "Should I ask whether it will rain?"] {
            #expect(QuestionWords.respell(question) == question)
        }
    }

    /// A definition, why it's windy, how sure the forecast is, pollen, a snowblower, salted roads, and weekdays against the
    /// weekend. Word for word, because older rules used to answer these and the answers weren't meant to change.
    @Test(arguments: [
        ("how's the pollen?", "Pollen isn't in this forecast, so I can't say how allergies will be."),
        ("what is pollen", "Pollen isn't in this forecast, so I can't say what the count means here."),
        ("what is a dew point?", "The dew point is the temperature the air has to cool to before dew forms. Right now it's about 27°F, which is dry."),
        ("what is wind chill", "Wind chill is how much colder it feels when the wind pulls heat away. Right now it feels like about 34°F."),
        ("what does UV index mean?", "The UV index measures ultraviolet light, and how quickly it can burn skin. Right now it's about 1 (low)."),
        ("why is it so windy?", "The forecast doesn't say why it's windy. Wind Tuesday 9 AM–2 PM is 6 mph. Gusts 8 mph."),
        ("why is it so windy tomorrow?", "The forecast doesn't say why it's windy. Wind tomorrow is 8 mph. Gusts 14 mph."),
        ("why is it so windy this week?", "The forecast doesn't say why it's windy. Wind reaches 26 mph from Thursday morning to Thursday afternoon."),
        ("why is it raining?", "The forecast doesn't say why. No rain shows up in that part of the forecast."),
        ("why is it raining tomorrow?", "The forecast doesn't say why it's raining. Rain is likely near 4 PM, with about a 70% chance."),
        ("why so humid", "The forecast doesn't say why it's humid. The dew point is about 27°F right now, which is dry."),
        ("why is the sky blue", "The forecast doesn't say why. I can describe what it shows, not the cause."),
        ("should I buy a snowblower?", "Yes. About 1 in of snow is coming Friday, but this forecast can't tell you about the whole winter."),
        ("is the road salted?", "I can't say whether the roads are salted. Ice shows up Friday. The coldest temperature is about 27°F."),
        ("is the road salted tonight?", "I can't say whether the roads are salted. No ice shows up, and the coldest temperature is about 35°F."),
        ("is the weekend wetter than the weekdays?", "No. The weekdays are wetter than the weekend. Thursday's rain chance is about 100%, and the weekend's highest is about 5%."),
        ("weekend vs weekdays", "The weekdays are wetter than the weekend. Thursday's rain chance is about 100%, and the weekend's highest is about 5%."),
        ("is monday better than the other weekdays", "I can't compare those from this forecast."),
        ("how sure are you about the high on Christmas", "Fairly sure about Friday. The models agree on the high within about 2°."),
        ("will my flight be on time?", ForecastAssistantCopy.uncovered())
    ])
    func wordForWord(_ question: String, _ answer: String) { #expect(said(question, Self.december) == answer) }

    @Test(arguments: [
        ("why is it so windy this week?", "The forecast doesn't say why it's windy. No wind at or above 20 mph shows up in this forecast."),
        ("why so humid", "The forecast doesn't say why it's humid. The dew point is about 71°F right now, which is muggy."),
        ("should I buy a snowblower?", "No. No snow this week, but this forecast can't tell you about the whole winter."),
        ("is the road salted?", "I can't say whether the roads are salted. No ice shows up, and the coldest temperature is about 67°F.")
    ])
    func wordForWordInJuly(_ question: String, _ answer: String) { #expect(said(question, Self.july) == answer) }

    /// These used to answer something else: why, for "what is a good day", rain, for "warmer", and "Yes." for "when". One verdict contradicted
    /// its own sentence.
    @Test(arguments: [
        ("what is a good day for a picnic", "Tomorrow is the only good day for a picnic: dry, cloudy, around 54°F, light wind. Rain is expected from 4 PM tomorrow to 2 PM Thursday."),
        ("what is a good time to run", "Noon to 4 PM today: dry, cloudy, around 45°F, light wind."),
        ("what's a dew point", "The dew point is the temperature the air has to cool to before dew forms. Right now it's about 27°F, which is dry."),
        ("what's wind chill", "Wind chill is how much colder it feels when the wind pulls heat away. Right now it feels like about 34°F."),
        ("what is aqi", "The air quality index measures how polluted the air is, from 0 to 500, and lower is better."),
        ("what is a heat index", "The heat index is how hot it feels when humidity keeps sweat from drying. Right now it feels like about 34°F."),
        ("will the weekdays be wetter than the weekend", "Yes. The weekdays are wetter than the weekend. Thursday's rain chance is about 100%, and the weekend's highest is about 5%."),
        ("which is wetter, the weekend or the weekdays", "The weekdays are wetter than the weekend. Thursday's rain chance is about 100%, and the weekend's highest is about 5%."),
        ("will the weekend be warmer than the weekdays", "No. The weekend is colder than the weekdays, with an average high of 36°F against 48°F."),
        ("will the weekend be colder than the weekdays", "Yes. The weekend is colder than the weekdays, with an average high of 36°F against 48°F."),
        ("will the weekdays be warmer than the weekend", "Yes. The weekdays are warmer than the weekend, with an average high of 48°F against 36°F."),
        ("which is colder, the weekend or the weekdays", "The weekend is colder than the weekdays, with an average high of 36°F against 48°F."),
        ("will the weekend be nicer than the weekdays", "Yes. The weekend looks nicer than the weekdays: partly cloudy with an average high of 36°F, against cloudy and 48°F. It looks dry on 2 of 2 weekend days and 2 of 5 weekdays."),
        ("when will I need the snowblower", "About 1 in of snow is coming Friday, but this forecast can't tell you about the whole winter."),
        ("make sure I bring a coat", "It feels like 43°F around 3 PM and 37°F around 9 PM tonight."),
        // With "the", it's the reading.
        ("what's the dew point", "The humidity is 62% and the dew point is 27°F right now, which feels dry.")
    ])
    func answersWhatWasAsked(_ question: String, _ answer: String) { #expect(said(question, Self.december) == answer) }

    @Test(arguments: [
        ("what is aqi", "The air quality index measures how polluted the air is, from 0 to 500, and lower is better. Right now it's 112 (unhealthy for sensitive groups)."),
        ("what is a heat index", "The heat index is how hot it feels when humidity keeps sweat from drying. Right now it feels like about 97°F."),
        ("will the weekend be warmer than the weekdays", "No. The weekend is cooler than the weekdays, with an average high of 84°F against 89°F."),
        ("when will I need the snowblower", "No snow this week, but this forecast can't tell you about the whole winter.")
    ])
    func answersWhatWasAskedInJuly(_ question: String, _ answer: String) { #expect(said(question, Self.july) == answer) }

    /// Neither side is wetter when both are dry, or just as wet.
    @Test func neitherSideIsWetter() {
        let dry = "The weekend and the weekdays both look dry. The highest rain chance is about 0%."
        #expect(said("is the weekend wetter than the weekdays?", Self.dry) == "No. \(dry)")
        #expect(said("will the weekdays be wetter than the weekend", Self.dry) == "No. \(dry)")
        #expect(said("weekend vs weekdays", Self.dry) == dry)
        // "Look dry" is a go-ahead for a plan, but not for this.
        #expect(!ForecastReplies(AskQuestion("weekend vs weekdays", Self.dry)).needsSecondLook(dry))
        #expect(said("will the weekend be nicer than the weekdays", Self.dry).hasSuffix("Every day looks dry, but gusts reach 40 mph Wednesday."))
        var even = Self.december
        even.report.daily[4].precipitationProbability = 100
        #expect(said("will the weekdays be wetter than the weekend", even) == "No. The weekend and the weekdays look about the same. The rain chance reaches about 100% on both.")
    }

    /// Pollen isn't in the forecast, but frost is.
    @Test func frostCountsEvenNextToPollen() {
        let answer = said("will the frost kill the pollen", Self.december)
        #expect(answer.hasPrefix("Yes.") && answer.contains("19°F"), "\(answer)")
    }

    /// With no forecast at all, an answer says what's missing. Only what it's like right now is known.
    @Test(arguments: [
        ("Do I need a jacket tonight?", "I don't have enough of that forecast to say whether you'll want a jacket."),
        ("do I need gloves tonight?", "I don't have enough of that forecast to say whether you'll want gloves."),
        ("Will it rain during my walk at 3?", "I don't have those hours in this forecast, so I can't say whether it will rain."),
        ("is it going to rain this week?", "I can't tell whether it will rain. This forecast doesn't include those hours."),
        ("when will it rain?", "I can't tell when it will rain. This forecast doesn't include those hours."),
        ("whats the low tonight?", "I don't have tonight's low in this forecast."),
        ("how hot will it get tomorrow?", "I don't have those temperatures in this forecast."),
        ("HOW COLD IS IT", "It's about 38°F right now."),
        ("what's the dew point?", "Dew point now is 27°F (Dry). Humidity 62%."),
        ("Best day for yard work this week?", "I don't have enough of the daily forecast to pick a yard-work day."),
        ("best day to golf?", "I don't have enough of the daily forecast to pick a day for golf."),
        ("what is a good day for a picnic", "I don't have enough of the daily forecast to pick a day for a picnic."),
        ("which day is warmest?", "I don't have the daily forecast to say which day is warmest."),
        ("should I bring the plants inside?", "I don't have enough of the forecast to say whether to bring the plants inside."),
        ("what should I wear to the wedding?", "I don't have enough of the forecast to say what to wear."),
        ("is tomorrow warmer than today?", "I can't compare today and tomorrow from this forecast."),
        ("which is nicer, Saturday or Sunday?", "This forecast doesn't include both of those days, so I can't compare them."),
        ("will it be windy this afternoon?", "I can't tell whether it will be windy. Wind isn't in this forecast."),
        ("will there be thunder tonight", "No. No thunder shows up tonight."),
        ("will it frost?", "I can't tell whether it will freeze. Temperatures aren't in this forecast."),
        ("what's the air quality?", "Air quality isn't in this forecast."),
        ("when is sunset?", "Sunset isn't in this forecast."),
        ("do I need sunscreen tomorrow?", "I can't say whether you need sunscreen. UV isn't in this forecast."),
        ("How sure are you about Saturday?", "I don't have a confidence reading for that day."),
        ("should I buy a snowblower?", "I don't have a snow forecast, so I can't say whether you'd want a snowblower."),
        ("is the road salted?", "I can't say whether the roads are salted. This forecast doesn't include those hours.")
    ])
    func withoutAForecast(_ question: String, _ answer: String) {
        var empty = Self.december
        empty.report.hourly = []
        empty.report.daily = []
        #expect(ForecastAnswers.draft(question: question, snapshot: empty) == ForecastAnswerDraft(spoken: answer, canAnswer: false))
    }

    /// With Open-Meteo down, the weather service's hourly forecast can arrive without its daily one. The days come from the
    /// hours then, and the answers are the ones the whole forecast would get.
    @Test(arguments: ["is there a storm coming", "can I leave my dog in the car while I shop", "will it snow?", "weekend any good?", "which day is warmest?", "what's the weather tomorrow?",
                      "should I walk the dog?", "Do we get two dry days in a row anytime this week?", "Best day for yard work this week?", "is tomorrow warmer than today?"])
    func hoursAreEnough(_ question: String) {
        #expect(Self.hoursAlone.report.daily.isEmpty && !Self.hoursAlone.report.hourly.isEmpty)
        #expect(said(question, Self.hoursAlone) == said(question, Self.weatherService))
    }

    /// Seven hours of Monday say nothing about its high.
    @Test func aDayTheHoursOnlyBeginIsLeftOut() {
        var short = Self.hoursAlone
        short.report.hourly.removeAll { $0.time > Self.date(12, 28, 6) }
        #expect(said("how warm will it be monday", short).contains("past the end of this forecast, which runs through Sunday"), "\(said("how warm will it be monday", short))")
        #expect(said("how warm will it be sunday", short).contains("39°F"), "\(said("how warm will it be sunday", short))")
    }

    // MARK: Asking

    struct Ask: Sendable, CustomTestStringConvertible {
        var question: String
        var start: String?
        var says: [String]
        var never: [String]
        var testDescription: String { question }

        init(_ question: String, _ start: String?, _ says: [String], not never: [String] = []) {
            self.question = question
            self.start = start
            self.says = says
            self.never = never
        }
    }

    private func said(_ question: String, _ forecast: ForecastGroundingSnapshot) -> String {
        ForecastAnswers.draft(question: question, snapshot: forecast).spoken
    }

    private func check(_ ask: Ask, _ forecast: ForecastGroundingSnapshot) {
        let answer = said(ask.question, forecast)
        if let start = ask.start { #expect(answer.hasPrefix(start), "\(answer)") }
        for fact in ask.says { #expect(answer.contains(fact), "Missing “\(fact)”: \(answer)") }
        for word in ask.never { #expect(!answer.contains(word), "Has “\(word)”: \(answer)") }
    }

    // MARK: Forecasts

    private static let tz = TimeZone(identifier: "America/New_York")!
    private static let place = WeatherLocation(name: "New York", region: "New York", country: "United States", coordinate: Coordinate(latitude: 40.7, longitude: -74),
                                               timeZoneIdentifier: tz.identifier, countryCode: "US")

    private static func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        ForecastGrounding.calendar(tz).date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func celsius(_ fahrenheit: Double) -> Double { (fahrenheit - 32) / 1.8 }

    /// One day in °F, mph, percent, and inches.
    private struct Day {
        var low, high, wind, gust: Double
        var code: Int
        var chance, inches: Double
        var dew: Double?
    }

    private static func daily(_ days: [Day], month: Int, first: Int, sunrise: (Int, Int), sunset: (Int, Int)) -> [DailyForecast] {
        days.enumerated().map { offset, day in
            var result = DailyForecast(date: date(month, first + offset, 0), weatherCode: day.code, high: celsius(day.high), low: celsius(day.low),
                                       precipitationProbability: day.chance, precipitationSum: day.inches * 25.4, windSpeedMax: day.wind * 1.609, highSpread: 1.2)
            result.sources = [SourceReading(name: "NWS", high: celsius(day.high), low: celsius(day.low), weight: 2.5),
                              SourceReading(name: "ECMWF", high: celsius(day.high - 2), low: celsius(day.low - 1), weight: 1.5)]
            result.sunrise = date(month, first + offset, sunrise.0, sunrise.1)
            result.sunset = date(month, first + offset, sunset.0, sunset.1)
            return result
        }
    }

    static let december: ForecastGroundingSnapshot = {
        let now = date(12, 22, 9, 10)
        let days = [Day(low: 35, high: 46, wind: 8, gust: 14, code: 3, chance: 5, inches: 0),
                    Day(low: 38, high: 55, wind: 12, gust: 24, code: 61, chance: 70, inches: 0.22),
                    Day(low: 44, high: 61, wind: 26, gust: 48, code: 65, chance: 100, inches: 1.35),
                    Day(low: 27, high: 37, wind: 16, gust: 30, code: 73, chance: 75, inches: 0.12),
                    Day(low: 19, high: 33, wind: 14, gust: 25, code: 0, chance: 0, inches: 0),
                    Day(low: 22, high: 39, wind: 6, gust: 10, code: 2, chance: 5, inches: 0),
                    Day(low: 30, high: 41, wind: 9, gust: 15, code: 3, chance: 25, inches: 0.02)]
        var hourly: [HourlyForecast] = []
        for (d, day) in days.enumerated() {
            for h in 0..<24 {
                // Coolest at 7 AM, warmest at 3 PM.
                let temp = day.low + (day.high - day.low) * max(0, sin(Double(h - 7) / 16 * .pi))
                var chance = d == 0 ? 3 : day.chance > 30 ? 15 : day.chance, rain = 0.0, snow = 0.0, code = day.code
                switch d {
                case 1: (chance, rain, code) = h >= 16 ? (70, 0.7, 61) : (10, 0, 3)
                case 2: (chance, rain, code) = h >= 15 ? (20, 0, 3) : (5..<12).contains(h) ? (98, 3.6, 65) : (98, 1.1, 63)
                case 3: (chance, rain, snow, code) = (5..<11).contains(h) ? (75, 0.5, 0.6, 73) : (15, 0, 0, 3)
                default: break
                }
                let isGale = d == 2 && (6..<16).contains(h)
                let wind = day.wind * (isGale ? 1 : 0.7)
                var hour = HourlyForecast(time: date(12, 22 + d, h), temperature: celsius(temp), apparentTemperature: celsius(temp - (temp < 50 ? wind * 0.45 : 0)),
                                          precipitationProbability: chance, precipitation: rain, weatherCode: code, isDay: (7..<17).contains(h),
                                          uvIndex: (9..<15).contains(h) ? 1.4 : 0, windSpeed: wind * 1.609, windDirection: 200, humidity: chance > 50 ? 92 : 62,
                                          dewPoint: celsius(temp - 10), pressure: 1012, visibility: 16_000, windGust: day.gust * (isGale ? 1 : 0.6) * 1.609)
                hour.snowfall = snow
                hourly.append(hour)
            }
        }
        let current = CurrentConditions(time: now, temperature: celsius(38), apparentTemperature: celsius(34), humidity: 62, dewPoint: celsius(27), weatherCode: 3, isDay: true,
                                        precipitation: 0, cloudCover: 90, pressure: 1016, windSpeed: 9, windDirection: 190, windGust: 16, visibility: 16_000, uvIndex: 1)
        let report = WeatherReport(location: place, fetchedAt: now, timeZoneIdentifier: tz.identifier, current: current, hourly: hourly,
                                   daily: daily(days, month: 12, first: 22, sunrise: (7, 17), sunset: (16, 27)), minutely: [], isOfflineFallback: false)
        return ForecastGroundingSnapshot(report: report, units: .imperial, now: now, accuracy: nil)
    }()

    static let july: ForecastGroundingSnapshot = {
        let now = date(7, 14, 13, 30)
        let days = [Day(low: 74, high: 91, wind: 8, gust: 15, code: 2, chance: 10, inches: 0, dew: 71),
                    Day(low: 77, high: 95, wind: 12, gust: 40, code: 95, chance: 65, inches: 0.58, dew: 74),
                    Day(low: 73, high: 86, wind: 10, gust: 20, code: 80, chance: 40, inches: 0.08, dew: 69),
                    Day(low: 67, high: 84, wind: 9, gust: 17, code: 0, chance: 0, inches: 0, dew: 59),
                    Day(low: 65, high: 82, wind: 7, gust: 13, code: 1, chance: 0, inches: 0, dew: 57),
                    Day(low: 68, high: 85, wind: 8, gust: 15, code: 2, chance: 20, inches: 0, dew: 63),
                    Day(low: 71, high: 88, wind: 10, gust: 30, code: 95, chance: 45, inches: 0.25, dew: 70)]
        var hourly: [HourlyForecast] = []
        for (d, day) in days.enumerated() {
            let dew = day.dew ?? 60
            for h in 0..<24 {
                let warm = max(0, sin(Double(h - 5) / 20 * .pi)), temp = day.low + (day.high - day.low) * warm
                var chance = min(day.chance, 15), rain = 0.0, code = [80, 95].contains(day.code) ? 2 : day.code, gust = day.gust * 0.5
                switch d {
                case 1 where (16...20).contains(h): (chance, rain, code, gust) = (h == 18 ? 65 : 55, h == 17 || h == 18 ? 5.5 : 1.2, 95, day.gust)
                case 2 where (5...8).contains(h): (chance, rain, code) = (40, 0.5, 80)
                case 6 where (15...18).contains(h): (chance, rain, code, gust) = (45, 1.6, 95, day.gust)
                default: break
                }
                let heat = temp > 80 ? (temp - 80) * 0.35 + max(0, dew - 60) * 0.3 : 0
                hourly.append(HourlyForecast(time: date(7, 14 + d, h), temperature: celsius(temp), apparentTemperature: celsius(temp + heat), precipitationProbability: chance,
                                             precipitation: rain, weatherCode: code, isDay: (6..<21).contains(h), uvIndex: (10..<16).contains(h) ? 9 : (8..<18).contains(h) ? 4 : 0,
                                             windSpeed: day.wind * 0.8 * 1.609, windDirection: 220, humidity: min(96, 60 + (dew - 60) * 2 - warm * 20), dewPoint: celsius(dew),
                                             pressure: 1010, visibility: 16_000, windGust: gust * 1.609))
            }
        }
        let current = CurrentConditions(time: now, temperature: celsius(90), apparentTemperature: celsius(97), humidity: 54, dewPoint: celsius(71), weatherCode: 2, isDay: true,
                                        precipitation: 0, cloudCover: 40, pressure: 1010, windSpeed: 10, windDirection: 220, windGust: 19, visibility: 16_000, uvIndex: 9)
        var report = WeatherReport(location: place, fetchedAt: now, timeZoneIdentifier: tz.identifier, current: current, hourly: hourly,
                                   daily: daily(days, month: 7, first: 14, sunrise: (5, 36), sunset: (20, 26)), minutely: [], isOfflineFallback: false)
        report.airQuality = AirQuality(usAQI: 112, pm25: 20, pm10: 30, ozone: 90)
        report.alerts = [WeatherAlert(id: "heat", event: "Heat Advisory", headline: "Heat Advisory", severity: .moderate, urgency: nil, areaDescription: nil, description: "",
                                      instruction: nil, effective: now.addingTimeInterval(-3600), expires: date(7, 15, 20), ends: date(7, 15, 20), senderName: nil)]
        return ForecastGroundingSnapshot(report: report, units: .imperial, now: now, accuracy: nil)
    }()

    /// The July week with no rain in it.
    private static let dry: ForecastGroundingSnapshot = {
        var dry = july
        for i in dry.report.daily.indices { (dry.report.daily[i].precipitationProbability, dry.report.daily[i].precipitationSum, dry.report.daily[i].weatherCode) = (0, 0, 1) }
        for i in dry.report.hourly.indices { (dry.report.hourly[i].precipitationProbability, dry.report.hourly[i].precipitation, dry.report.hourly[i].weatherCode) = (0, 0, 1) }
        return dry
    }()

    /// The December week as the National Weather Service alone would have it, through the app's own code for that.
    static let weatherService = weatherService(hasDays: true)
    private static let hoursAlone = weatherService(hasDays: false)

    private static func weatherService(hasDays: Bool) -> ForecastGroundingSnapshot {
        let words = [0: "Sunny", 1: "Mostly Sunny", 2: "Partly Cloudy", 61: "Light Rain", 63: "Rain", 65: "Heavy Rain", 73: "Snow"]
        let hours = december.report.hourly.map { hour in
            NWSPeriod(name: "", startTime: hour.time, endTime: hour.time.addingTimeInterval(3600), isDaytime: hour.isDay, temperatureC: hour.temperature,
                      probabilityOfPrecipitation: hour.precipitationProbability, relativeHumidity: hour.humidity, windSpeedKmh: hour.windSpeed, windDirection: hour.windDirection,
                      shortForecast: words[hour.weatherCode] ?? "Cloudy", detailedForecast: "")
        }
        let days = december.report.daily.map { day in
            NWSPeriod(name: "", startTime: day.date.addingTimeInterval(6 * 3600), endTime: day.date.addingTimeInterval(18 * 3600), isDaytime: true, temperatureC: day.high,
                      probabilityOfPrecipitation: day.precipitationProbability, relativeHumidity: nil, windSpeedKmh: nil, windDirection: nil, shortForecast: words[day.weatherCode] ?? "Cloudy",
                      detailedForecast: day.date == date(12, 24, 0) ? "Rain, mainly before 2pm. High near 61. New rainfall amounts between 1 and 2 inches possible." : "")
        }
        let parts = NWSOnlyForecast.build(periods: hasDays ? days : [], hourlyPeriods: hours, coordinate: place.coordinate, timeZone: tz, now: december.now)!
        return backup(parts.current, parts.hourly, parts.daily)
    }

    /// The same week from MET Norway: hourly for 60 hours, then every six hours with no rain or sky.
    private static let metNorway: ForecastGroundingSnapshot = {
        let symbols = [0: "clearsky_day", 61: "lightrain", 63: "rain", 65: "heavyrain", 73: "snow"]
        let ahead = december.report.hourly.filter { $0.time > december.now.addingTimeInterval(-3600) }
        let hours = ahead.enumerated().filter { $0.offset < 60 || $0.offset % 6 == 0 }.map { i, hour in
            MetNorwayDisplay.Hour(time: hour.time, temperatureC: hour.temperature, windKmh: hour.windSpeed, precipMM: i < 60 ? hour.precipitation : nil,
                                  symbolCode: i < 60 ? symbols[hour.weatherCode] ?? "cloudy" : nil)
        }
        let parts = MetNorwayDisplay.build(hours: hours, coordinate: place.coordinate, timeZone: tz, now: december.now)!
        return backup(parts.current, parts.hourly, parts.daily)
    }()

    private static func backup(_ current: CurrentConditions, _ hourly: [HourlyForecast], _ daily: [DailyForecast]) -> ForecastGroundingSnapshot {
        let report = WeatherReport(location: place, fetchedAt: december.now, timeZoneIdentifier: tz.identifier, current: current, hourly: hourly, daily: daily, minutely: [], isOfflineFallback: false)
        return ForecastGroundingSnapshot(report: report, units: .imperial, now: december.now, accuracy: nil)
    }
}
