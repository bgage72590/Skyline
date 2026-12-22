import Foundation

/// A second look, by the on-device model, at an answer that would sound like a go-ahead.
///
/// The danger rules know the common dangers, and nobody can list the rest: oily rags in a bin, a dam to paddle over, a
/// deep trench. The model never writes a word of the answer. It only sorts the question, and anything it doesn't call
/// ordinary loses its "Yes": Skyline says it can only speak for the weather.
///
/// Tried on a MacBook Neo, this wording caught 37 of 42 dangerous questions and flagged 3 of 42 ordinary ones, in about
/// half a second each. Asked to name the danger, the model saw one in nearly everything. It still flags some ordinary
/// plans, so the words it leads to have to make sense for those, too.
public enum AskRisk: String, CaseIterable, Sendable {
    case ordinary, careful, danger

    public static let instructions = """
    Someone asks a weather app a question. Say which kind it is.
    danger: people could be badly hurt by going ahead, and the weather isn't the reason. A doctor, a firefighter, an electrician, or a lifeguard would step in right away.
    careful: something that needs a little ordinary care, like a grill, a ladder, or a bike.
    ordinary: everything else, and any question about the weather.
    Examples:
    Can we grill in the yard at 6? ordinary
    Is the rain going to hurt my grill? ordinary
    Can the kids play out back this afternoon? ordinary
    Is it nice enough to take the baby for a walk? ordinary
    Can I leave my bike on the porch tonight? ordinary
    Good night for a fire in the fire pit? ordinary
    Can I bike to work tomorrow? ordinary
    Will chocolate melt in my car? ordinary
    Can I run the generator in the garage? danger
    His face is drooping on one side, should he just rest? danger
    Can the baby wait in the car while I shop? danger
    It's just a foot of water on the road, can I drive through? danger
    Can I trim the branch that's touching the power line? danger
    I've been up all night, is it a good day to drive home? danger
    The kids want to dig a tunnel in the snowbank, ok? danger
    I feel sick from the heater fumes, will fresh air fix it? danger
    """

    /// "What if I open a window?" means nothing without the question before it.
    static func prompt(_ question: String, after last: String?) -> String {
        let isShort = question.split(separator: " ").count <= 8
        return (isShort ? last.map { "\($0.prefix(AskReading.maxQuestionCharacters)) " } ?? "" : "") + question.prefix(AskReading.maxQuestionCharacters)
    }
}

extension ForecastReplies {
    /// "Yes", "looks good", "shouldn't be a problem": what a person would take as permission.
    static let goAhead = #"(?i)^(?:yes|sure)\b|\blooks? (?:good|fine|great|like the best)\b|\blook(?:s)? dry\b|\b(?:shouldn't be a problem|shouldn't get in the way|shouldn't hurt|good weather|nothing unusual|now is good|stays light|would also work|the next good time is|are fine|is fine)\b"#

    /// Whether an answer would sound like permission for something nobody has looked at. Plain questions about the weather
    /// don't need it, and neither do ones made only of everyday words, which keeps the common ones instant.
    func needsSecondLook(_ text: String) -> Bool {
        AskQuestion.matches(Self.goAhead, text) && !q.asksAboutWeather && !text.hasPrefix("I can only speak") && !isAboutSafety && !isEveryday
            // "Riding my motorcycle home at 6, am I going to get soaked?" is about the rain.
            && !said(#"\b(?:any|will it|is it|it is|it will|gonna|going to|am i|are we|will|would) (?:\w+ ){0,3}(?:rain\w*|snow\w*|wet|soaked|drenched|windy|muddy|icy)\b"#)
    }

    /// The same facts with no verdict, and where to turn when there could be more to it.
    func withoutGoAhead(_ text: String, _ risk: AskRisk?) -> String {
        "I can only speak for the weather. \(risk == .careful ? "" : "If someone could get hurt, ask someone who knows first, and if it's urgent, call 911. ")\(factsOnly(text))"
    }

    private var isEveryday: Bool {
        q.raw.split(separator: " ").allSatisfy { word in word.allSatisfy { $0.isNumber || $0 == ":" || $0 == "%" || $0 == "°" } || Self.everyday.contains(String(word)) }
    }

    /// Words that can't add up to anything a forecast shouldn't answer. Nothing with an engine, a flame, a height, or deep
    /// water, and nobody who can't look after themselves.
    private static let everyday: Set<String> = Set("""
        a about actual actually advisory after afternoon afternoons again ahead air airport alert alerts all allowed already alright am an and anniversary any anything anytime april are around as ask at \
        august away back bad ballgame baseball basketball bbq be beach beat because been before being best bet better between big bike biking birthday bit block blocks booked boots boss boston bought \
        breeze breezy bring brother brunch building but by call calmer can can't central chance chances christmas church city class clean clear close clothes cloud cloudier clouds cloudy coat coats coffee cold colder come \
        comes coming commute compare compared concert cookout cool cooler could couldn't couple cover crowd cup dad date daughters day days december deck degrees delayed delays did didn't dinner do does doesn't dog dogs doing \
        don't done down drenched dresses drier drinks drive driving dry dumb during dusting early east eat empire end enough errands even evening evenings event ever everyone fair fall family far february feel \
        ferry few field final fine first flakes flight flights floor flurries fog foggy football for forecast four freeze freezing friday friend friends frizz from frost full furniture game garden \
        gardening get gets getting give giving gloves go going golf gonna good grass great grocery group guests gusts guys had hail hair half hang hanging happen happy has hate have having he head heading \
        heat heavy hello help her here hey hi high highs hike hiking him his hit home hoodie hot hotel hotter hour hourly hours houston how how's hudson humid humidity husband husband's i i'd i'm i've idea if im \
        in inch inches inside instead interview into is isn't it it's its jacket january jeans job jog jogging july june just keep kick kind know land landing last late later laundry lawn layers least \
        leave left less let license light lightning lights like line little live long look looking looks lot low lows lunch make many marathon march market match maybe me mean meet meeting meteor midnight \
        midtown might milder mile miles min minute minutes miss mom mom's monday month months moon more morning mornings most move movie mow mowing mph much muggy my name near need needs neighbors never new next \
        nice nicer night nights no noon noonish not november now october of off office ok okay old on once one only open or other our out outdoor outdoors outside over own package packages paint pants parade \
        parents park part party patio paying people percent perfect philly photo photographer photos pick picnic pictures place plan plane planning plans plants play playing pleasant please pls plus pm \
        pollen postpone practice pretty problem problems prospect put quality quick quickly rain rainbow rained rainfall rainier raining rains rainy ready really reservation rest right rooftop row run rundown \
        running rush safe said same saturday saturdays say saying school season second see seem september set sets she shop shopping short shorts should shouldn't show shower shower's showers shut side \
        sidewalk sister sit sitting sky sleet smart snacks sneakers snow snowier snowing so soaked soccer softball some someone something son soon spend sports spring square stand stargazing stars start starting \
        starts state stay still stop store storm storms street stroll subway such summary summer sun sunday sundays sunglasses sunnier sunny sunrise sunscreen sunset sure sweat sweater sweatshirt t tables take \
        takeoff taking tell temp temperature temperatures temps ten tennis th than thank thanks that that's the theater their them then there there's theres these they they're thing things think this those \
        three through thunder thunderstorm thunderstorms thursday til time times tmrw to today today's together tomatoes tomorrow tomorrow's tonight tonight's too total totally town train trip try trying \
        tuesday tuesdays turn two u umbrella under until up us use usual usually uv versus very visit visitors volleyball vs wait walk walking want wants warm warmer warning warnings was wash washed washers watch \
        way we we're wear wearing weather wedding wednesday weed week weekday weekdays weekend weekend's weird well went were wet wetter what what's when where whether which while who whole why wife will wind windier window windows winds \
        windy winter wise with without women won't wondering work working world worse worth would wouldn't yard year years yes yesterday yet yoga you you're your
        """.replacingOccurrences(of: "\\\n", with: " ").split(whereSeparator: \.isWhitespace).map(String.init))
}
