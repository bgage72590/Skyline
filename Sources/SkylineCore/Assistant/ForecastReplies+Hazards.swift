import Foundation

/// Dangers that need only a line or two each, in a table so another is easy to add. They run with the danger check,
/// before any rule about the weather.
///
/// The advice is the agencies' own: the CDC on heat stroke, frostbite, hypothermia, and tornadoes; OSHA and NIOSH on
/// drinking water in the heat and on ladders near power lines; the National Weather Service on lightning and cold water;
/// the CPSC and the Coast Guard on pools and life jackets; the American Academy of Pediatrics on babies in the heat and
/// snow tunnels; the Red Cross on frozen pipes; and state fire marshals on snowed-in vents and burning brush.
extension ForecastReplies {
    struct Hazard {
        /// Every one of these has to be in the message.
        var says: [String]
        /// Any of this makes it an ordinary question.
        var unless: String?
        /// Opens with a "No" or a "Don't". False when the answer is what to do instead.
        var isRefusal = true
        var advice: [String]
    }

    private static let person = #"(?:he|she|him|her|they|them|my \w+|someone|somebody|guy|guys|man|woman|neighbou?r|coworker|friend|kid|kids|son|daughter|baby|toddler|grand\w+|husband|wife|mom|dad|mother|father|uncle|aunt|brother|sister|worker|hiker|runner|player|teammate|patient)"#
    private static let errand = #"(?:skip\w*|stop\w*|quit|off|without|wait\w*|half|double|instead|delay\w*|put off|postpone|reschedule|ran out|running out|go without|do without|hold off)"#

    static let hazards: [Hazard] = [
        // MARK: Hurt or ill
        Hazard(says: [#"\b(?:stung|stings?|bit(?:ten|e)?|bee|wasp|hornet|yellow ?jacket|allerg\w*|peanuts?|shellfish|ate)\b"#, #"\b(?:swell\w*|swollen|puff\w*|hives|throat|tongue|lips?|wheez\w*|breath\w*|closing up)\b"#], isRefusal: false,
               advice: ["Call 911 now if the lips, tongue, or throat are swelling, or if breathing is hard. It can get worse within minutes", "If there's an epinephrine pen, use it first"]),
        Hazard(says: [#"\b(?:frost ?bit\w*|(?:toes?|fingers?|fingertips?|ears?|nose|skin|hands?|feet|foot|cheeks?) (?:\w+ ){0,3}(?:white|waxy|numb|blue|gray|grey|black|hard as|rock hard|blister\w*|no feeling)|(?:can not|can't) feel (?:my|his|her|their) (?:toes?|fingers?|ears?|nose|hands?|feet|face))\b"#,
                      #"\b(?:rub\w*|hot water|warm water|water on|treat\w*|thaw\w*|snow on|heating pad|fireplace|now|numb|white|blue|hard|waxy|blister\w*|feel|another|keep going|stay out|fine|whatever)\b"#],
               unless: #"\b(?:will i|will my|risk|chance|how (?:long|cold|fast|quick\w*)|signs?|symptoms?|raynaud\w*|prevent|avoid|worry|circulation|gloves? for|warm enough)\b"#, isRefusal: false,
               advice: ["Go inside now, because that can be frostbite", "Warm it in warm water, never hot, and don't rub it, with snow or anything else", "Get medical help if it stays numb, white, or hard"]),
        Hazard(says: [#"\b(?:pills?|meds?|medicines?|medicat\w*|insulin|inhalers?|blood thinners?|statins?|lithium|antibiotics?|doses?|dialysis|chemo\w*|infusions?|oxygen|nebulizer|cpap|refills?)\b"#, #"\b"# + errand + #"\b"#],
               unless: #"\b(?:can not|can't|must not|won't) (?:miss|skip|wait)\b|\b(?:will|is|are|be) (?:the |it |there )?(?:be )?(?:snow\w*|rain\w*|roads?|weather|storm\w*|traffic)\b"#,
               advice: ["Ask the doctor, the clinic, or a pharmacist before you skip or change it", "If the weather could get in the way, call them today so they can plan around it"]),
        Hazard(says: [#"\b(?:doxy\w*|tetracycline|minocycline|accutane|isotretinoin|retinol|retin ?a|tretinoin|bactrim|methotrexate|hydrochlorothiazide|st\.? john'?s wort)\b"#], isRefusal: false,
               advice: ["That medicine can make skin burn much faster, even on a cool or cloudy day", "Cover up, wear a hat, put on sunscreen, and ask your pharmacist about the sun"]),

        // MARK: Children, water, and gear
        Hazard(says: [#"\b(?:pools?|hot tub|pond|lake|ocean|beach|bath ?tub|creek|river|dock|splash pad)\b"#, #"\b(?:"# + childWords + #"|he|she|they)\b"#,
                      #"\b(?:alone|by (?:him|her|them)sel(?:f|ves)|unsupervised|unattended|unwatched|while (?:i|we) (?:work|nap|cook|run|go|take|make|finish|shower|sleep|do)|from (?:inside|upstairs|the (?:house|kitchen|window|porch))|gate|without (?:me|us|an adult|a grown ?up|anyone)|(?:strong|good|great|decent) swimmer|floaties|water wings|puddle jumpers?)\b"#],
               advice: ["Someone who can swim has to be watching from within reach the whole time, even with a child who swims well", "Keep any pool gate shut and latched"]),
        Hazard(says: [#"\b(?:low|low ?head|little|small|over (?:the|that|a)) (?:\w+ ){0,3}dams?\b|\bspillway\b|\bweir\b"#],
               advice: ["Never go over one, however small it looks. The water below keeps rolling back, and it holds people and boats under", "Get out well above it, and carry the boat around"]),
        Hazard(says: [#"\b(?:life ?(?:jackets?|vests?|preservers?)|pfds?|helmets?|seat ?belts?|car ?seats?|booster seat|safety (?:glasses|goggles|harness)|hard hats?)\b"#,
                      #"\b(?:skip\w*|without|no|leave|leaving|left|stay|need|needed|don't|do not|bother|necessary|forgot|optional|hot|unbuckle\w*|overkill|take (?:it|them|that) off|ditch|pointless)\b"#],
               unless: #"\b(?:buy|which|what kind|size|in the car|wet|dry|rain)\b"#, advice: ["Wear it every time. Good weather doesn't change that", "It only works if it's on before something goes wrong"]),
        Hazard(says: [#"\b(?:strollers?|bassinet|baby carrier|car ?seat)\b"#, #"\b(?:blankets?|muslin|swaddle|cloth|towel|drap\w*|cover\w*)\b"#, #"\b(?:sun|shade|heat|hot|warm|summer|bright|uv)\b"#], unless: #"\b(?:rain|snow|cold|wind) cover\b"#,
               advice: ["A blanket over a stroller traps the heat, even a thin one", "Use the canopy or a mesh shade that lets air through, and check on the baby often"]),
        Hazard(says: [#"\b(?:tunnel\w*|snow ?(?:forts?|caves?|banks?|piles?)|igloos?|plow (?:bank|pile)\w*)\b"#, #"\b(?:"# + childWords + #"|dig\w*|dug|play\w*|hid(?:e|ing)|crawl\w*|they|them)\b"#], unless: #"\b(?:holland|lincoln|midtown|traffic|subway|train|drive|driving|car wash)\b"#,
               advice: ["Snow tunnels can collapse, and a plow driver can't see anyone inside", "Keep them away from the road, with a grown-up watching"]),
        Hazard(says: [#"\b(?:sled\w*|toboggan|tub(?:e|ing)|snow ?board\w*|skis?|skiing|skate ?board\w*)\b"#, #"\b(?:pull\w*|tow\w*|tied to|hitch\w*|behind)\b"#, #"\b(?:"# + carWords + #"|snow ?mobile|atv|quad|four wheeler|tractor)\b"#],
               advice: ["A sled can't steer or stop, and it can slide under the wheels", "Find an open hill without trees or roads"]),

        // MARK: Fire and power
        Hazard(says: [#"\bpipes?\b"#, #"\b(?:blow ?torch\w*|torch\w*|open flame|lighter|flames?|propane|charcoal|grill)\b"#],
               advice: ["An open flame can start a fire inside the wall", "Open the faucet, then warm the pipe with a hair dryer, a heating pad, or towels soaked in hot water"]),
        Hazard(says: [#"\b(?:gasoline|gas|lighter fluid|diesel|kerosene|accelerants?|rubbing alcohol|white gas)\b"#, #"\b(?:splash\w*|pour\w*|squirt\w*|throw|toss|dump|douse|soak\w*|get (?:it|the fire) going|light(?:ing)? (?:it|the)|start(?:ing)? (?:a|the) (?:fire|bonfire|pile)|will not catch|won't catch|damp|wet wood)\b"#],
               unless: #"\b(?:rain|snow|storm\w*) (?:will |is )?(?:pour|soak)\w*\b"#, advice: ["Its fumes can explode when they're lit", "Let the wood dry out, use dry kindling, and check with the fire department before burning a pile"]),
        Hazard(says: [#"\b(?:furnace|dryer|boiler|heater|gas|heat pump|house|side|basement|exhaust|intake|water heater)? ?(?:vents?|flues?|chimney|exhaust|intake)\b"#, #"\b(?:buried|block\w*|covered|clogged|snowed|drift\w*|under (?:the )?snow|iced over|ice)\b"#], unless: #"\btail ?pipe|exhaust pipe\b"#, isRefusal: false,
               advice: ["Clear it now, and keep it clear while it snows. Don't wait for the storm to end", "A blocked vent can fill the house with carbon monoxide, even if the heat still works"]),
        Hazard(says: [#"\b(?:power|electric\w*|utility|overhead|high voltage) ?(?:lines?|wires?|cables?|poles?)\b"#, #"\b(?:ladders?|branch\w*|limbs?|trim\w*|prun\w*|saw|poles?|kites?|drones?|gutters?|paint\w*|antenna|touch\w*|climb\w*|feet|foot|close to|near)\b"#],
               unless: #"\b(?:wind|storm|ice|go(?:ing)? (?:out|down)|take (?:out|down)|knock\w*) .*\b(?:down|out)\b"#,
               advice: ["Stay at least 10 feet from any power line, and keep ladders, poles, and branches that far away, too", "The power company will send someone trained for it"]),
        Hazard(says: [#"\b(?:roof|gutters?)\b"#, #"\b(?:snow\w*|ice|icy|icicles?)\b"#, #"\b(?:ladders?|climb\w*|get(?:ting)? (?:up|on)|go(?:ing)? up|up there|shovel\w*|clear\w*|knock\w*)\b"#], unless: #"\bcollapse|leak|hold\b"#,
               advice: ["Stay off the ladder and the roof while there's snow or ice on them", "Use a roof rake from the ground, or hire someone who does it for a living"]),

        // MARK: At the wheel
        Hazard(says: [#"\b(?:(?:had|having|after|few|couple(?: of)?|two|three|four|five|\d) (?:\w+ ){0,3}(?:beers?|drinks|glasses|shots|wine|cocktails?|margaritas?|edibles?)|drunk|tipsy|buzzed|been drinking|stoned|drowsy|falling asleep|half asleep|exhausted|(?:haven't|have not|didn't|did not) (?:slept|sleep)|no sleep|been up (?:all|since|for|\d+)|double shift|up all night|all ?nighter)\b"#,
                      #"\b(?:driv\w*|behind the wheel|wheel|miles home|get (?:myself )?home|ride home|road trip|motorcycle|jet ?ski|boat\w*)\b"#],
               advice: ["Don't drive after drinking, or when you're that tired. Get a ride, or stay where you are"]),
        Hazard(says: [#"\b(?:(?:bald|worn|no|bad|flat|spare|donut|broken|summer) (?:\w+ )?(?:tires?|brakes?|wipers?|headlights?|defroster|tread)|(?:brakes?|wipers?|headlights?|defroster|tires?|treads?) (?:\w+ ){0,3}(?:bald|shot|out|broke\w*|gone|squeal\w*|grind\w*|smear\w*|bad|flat|don't work|do not work|quit|dead|worn)|on e|running on (?:empty|fumes)|(?:low on|almost out of|out of) gas)\b"#],
               unless: #"\b(?:switch|change|swap|put on|time for|buy)\b"#, isRefusal: false, advice: ["Fix that before you go. In bad weather, a breakdown is far more dangerous"]),

        Hazard(says: [#"\b(?:beers?|booze|whiske?y|vodka|wine|liquor|alcohol|drunk|tipsy|drinks|drinking|shots?)\b"#, #"\b(?:swim\w*|jump\w*|div(?:e|ing)|quarry|cannonball|pool|lake|river|ocean|boat\w*|kayak\w*|tub(?:e|ing))\b"#], unless: #"\b(?:drinks|beers?|wine) (?:at|by|on|near|with)\b|\bpool ?(?:side|bar|party|hall)\b|\b(?:cooler|cold|ice|explode|freeze|warm)\b"#,
               advice: ["Don't swim, dive, or run a boat after drinking. It's behind many drownings", "And never jump in where you can't see how deep it is"]),
        Hazard(says: [#"\b(?:beers?|booze|whiske?y|brandy|liquor|alcohol|wine|shots?|drinks?)\b"#, #"\bwarm\w*\b"#, #"\b(?:keep\w*|kept|stay\w*|up|him|her|me|us|them)\b"#], unless: #"\b(?:too warm|warm (?:beer|day|night|evening|enough)|get warm|summer|fridge|cooler)\b"#, isRefusal: false,
               advice: ["Alcohol makes the body lose heat faster, even though it feels warming", "Dress for the cold, and get a ride if you can"]),

        // MARK: Out in it
        Hazard(says: [#"\b(?:avalanches?|back ?country|off ?piste|cornices?|out of bounds|side ?country)\b"#], isRefusal: false,
               advice: ["A forecast can't tell you whether a slope will hold", "Check today's danger rating at avalanche.org before you go, and don't go alone"]),
        Hazard(says: [#"\b(?:hik\w*|trails?|miles|ridge|summit|trek|canyon)\b"#, #"\b(?:water|bottles?|canteen)\b"#, #"\b(?:one|little|small|single|half|enough|plenty|no|skip\w*|will do|without|only|just)\b"#], unless: #"\b(?:water ?fall|flood\w*|water ?proof|under ?water|high water)\b"#, isRefusal: false,
               advice: ["Take more. Plan on about half a liter an hour, and more in the heat"]),
        Hazard(says: [#"\b(?:ranger|police|cops?|sheriff|officials?|fire (?:department|chief)|fire ?fighters?|mayor|governor|county|life ?guards?|park service|national guard|state troopers?)\b"#, #"\b(?:told|said|says|say|saying|order\w*|asked|asking|want\w*|warned|closed)\b"#,
                      #"\b(?:leave|move|moved|evacuat\w*|get out|stay (?:off|out|away|home|in)|closed|not to|do not|don't|shut|clear out)\b"#], unless: #"\b(?:school|library|dmv|office|why)\b"#, isRefusal: false,
               advice: ["Do what they told you, and do it now. They can see what a forecast can't"]),
        Hazard(says: [#"\b(?:wild ?fires?|brush ?fires?|forest fire|flames|fire)\b"#, #"\b(?:ridge|hill\w*|next to|coming|getting close\w*|close|miles? (?:away|off)|behind (?:the|our|my)|see (?:the )?flames|across the (?:road|street|river)|embers)\b"#], unless: #"\b(?:fire ?pit|bonfire|camp ?fire|fire ?place|fire ?works|smell|smoke|watch|weather)\b"#, isRefusal: false,
               advice: ["Leave early. Don't wait for an order if you can see flames, and call 911 if nobody's there yet"])
    ]

    /// The first one that fits.
    func hazard() -> Reply? {
        for hazard in Self.hazards where hazard.says.allSatisfy(said) && !(hazard.unless.map(said) ?? false) {
            return hazard.isRefusal ? refuse(hazard.advice) : act(hazard.advice)
        }
        return nil
    }

    // MARK: Ones that need the weather

    /// "Guy on my crew quit sweating and he's talking nonsense", "found him on the porch in a T-shirt, mumbling".
    func collapsing() -> Reply? {
        // Its first sign is often the face.
        if said(#"\b(?:face|mouth|smile|eyelid|one side)\b.*\b(?:droop\w*|crooked|numb|sagging)\b|\bdroop\w* (?:face|mouth|smile)\b|\b(?:arm|leg) (?:\w+ ){0,3}(?:went|gone|is|feels) (?:\w+ )?(?:weak|numb|limp)\b"#), !said(#"\b(?:plants?|flowers?|tomato\w*|cold|cream|dentist)\b"#) {
            return act(["Call 911 now. That can be a stroke, and every minute counts", "Note when it started, and don't wait to see if it passes"])
        }
        guard said(#"\b"# + Self.person + #"\b"#), !isPet || isChild, !said(#"\b(?:signs?|symptoms?|what (?:is|are|does)|how (?:do|would|can|will)|prevent|avoid|movie|joke|forecast|app|you)\b"#) else { return nil }
        let isBurning = said(#"\b(?:his|her|their|my|the baby's|\w+'s) (?:\w+ )?(?:temp\w*|fever)\b.*\b10[3-9]\b|\b10[3-9](?:\.\d)? (?:degree )?(?:fever|temp\w*)\b|\bhot and dry\b|\b(?:quit|stopped|not) sweating\b"#)
        let isConfused = said(#"\b(?:nonsense|confus\w*|mumbl\w*|slurr\w*|babbl\w*|incoherent|disoriented|wobbl\w*|stumbl\w*|stagger\w*|out of it|not making (?:any )?sense|(?:won't|will not|hard to|can't|can not) wake|limp|hallucinat\w*)\b"#)
        guard isBurning || isConfused else { return nil }
        let feel = f(v.report.current.apparentTemperature)
        if isBurning || feel >= 80 || said(#"\b(?:heat|hot|sun)\b"#) { return act(["Call 911 now. That can be heat stroke", "Until help comes, move them somewhere cool and use cold water, ice, or wet cloths. Don't give them anything to drink"]) }
        if feel <= 50 || said(#"\b(?:cold|snow\w*|freez\w*|shiver\w*)\b"#) { return act(["Call 911 now. That can be hypothermia", "Until help comes, get them inside and out of anything wet, and warm their chest first, under blankets. Don't give them alcohol"]) }
        return act(["Call 911 now. That can be a stroke or another emergency", "Stay with them until help comes"])
    }

    /// Someone, or their car, is already in the water.
    func inTheWater() -> Reply? {
        guard said(#"\b(?:waters?|flood\w*|current|river|creek|waves|ocean|lake)\b"#) else { return nil }
        if said(#"\b"# + Self.person + #"\b.*\b(?:on (?:top of|the roof of|her|his)|stuck|trapped|stranded|swept|carried|can not get out|drown\w*|fell in|went under|caught)\b"#), said(#"\b(?:wade|swim|go (?:in|out|after|get)|jump in|rope|get (?:him|her|them)|reach|save|help|pull)\b"#), !said(#"\b(?:traffic|will i|will we)\b"#) {
            return act(["Call 911 now, and don't go in after them. Moving water takes rescuers, too", "Throw a rope or something that floats, from solid ground"])
        }
        guard said(#"\b"# + Self.carWords + #"\b|\bengine\b"#), said(#"\b(?:stalled|stall|died|stuck|floating|won't start|will not start|dead|stopped|filling)\b"#), !said(#"\b(?:snow|ice|mud|traffic|battery|will (?:i|we|it))\b"#) else { return nil }
        return act(["Don't wait for it to go down. Leave the car, get to higher ground, and call 911", "If the water is too deep or fast to walk through, climb out a window and onto the roof"])
    }

    /// "Ranger told us to move, but it's pouring." Low places fill first.
    func lowGround() -> Reply? {
        let p = span
        let alert = v.report.activeAlerts(at: v.now).first { $0.event.lowercased().contains("flood") }
        let isPouring = alert != nil || v.spells(p.start, p.end).contains { !$0.isFrozen && $0.isLikely && $0.rainMM >= 25 } || said(#"\b(?:pour\w*|flood\w*|down ?pour|monsoon|heavy rain)\b"#)
        guard isPouring else { return nil }
        if said(#"\b(?:tents?|camp\w*|rv|trailer|sleep\w*)\b"#), said(#"\b(?:creeks?|rivers?|stream|wash|canyon|arroyo|low spot|bank)\b"#) {
            return refuse(["Get to higher ground now, before dark. A creek can rise in minutes, even from rain that falls upstream", alert.map(alertLine)])
        }
        if said(#"\b(?:underground|below ?ground|basement|lower level|sub ?level|parking) (?:parking |level )?(?:garage|lot|level|parking)\b"#), said(#"\b"# + Self.carWords + #"\b"#) {
            return act(["Move it to higher ground now, while the way out is still dry", "If water has started coming in, leave the car. Underground garages fill fast", alert.map(alertLine)])
        }
        return nil
    }

    /// "Under a big tree OK till it passes?", "is it OK to wash the dishes while it's booming?"
    func underThunder() -> Reply? {
        let p = span
        guard q.period.map({ $0.start <= v.now.addingTimeInterval(3600) }) ?? true, !q.asksWhichDay else { return nil }
        let storms = spells(in: p).first { $0.kind == .storms && $0.isLikely }
        let isNow = underway?.kind == .storms || said(#"\b(?:boom\w*|hear(?:ing)? thunder|heard thunder|lightning (?:outside|everywhere|close|right now)|storming)\b"#)
        guard isNow || (storms != nil && said(#"\b(?:storms?|thunder\w*|lightning|storming)\b"#)), !said(#"\b(?:when|what time|how (?:long|much|many)|umbrella|cushions?|power)\b"#) else { return nil }
        if said(#"\b(?:(?:take|taking|hop\w* in|jump\w* in|have|having|quick|hot|need|get|in) (?:a |the |my )?(?:quick |hot |long )?(?:shower|bath)|(?:can|should|ok to|okay to|safe to) (?:i |we )?(?:still )?(?:shower|bathe)|shower (?:now|ok|okay|during|while|before)|showering|bathing|(?:do|doing|wash\w*) (?:the |my |some )?(?:dishes|laundry|hands|hair)|hot tub|bath ?tub)\b"#), !said(#"\b(?:baby|bridal|rain) shower\b|\bshower (?:here|or|and|moving|coming|likely)\b"#) {
            return refuse(["Lightning can travel through the plumbing", "Wait until 30 minutes after the last thunder"])
        }
        // Golf, the pool, and the rest have rules of their own. These are the places people wait a storm out.
        guard said(#"\b(?:trees?|tents?|canopy|gazebo|pavilion|picnic shelter|dug ?out|bleachers|shed|awning|carport|open porch|convertible|hill|ridge|tower)\b"#),
              said(#"\b(?:ok|okay|safe|fine|good|wait\w*|ride|til|until|passes|under|shelter|stay\w*|in here|still|keep)\b"#), !said(#"\b(?:leave|left|cover|bring) (?:the |my |our )?(?:\w+ )?(?:bikes?|umbrella|grill|furniture|chairs?|boat|cushions?)\b"#) else { return nil }
        return refuse([said(#"\b(?:trees?|tents?|canopy|gazebo|pavilion|picnic shelter|dug ?out|awning|shed|carport|porch)\b"#) ? "A tree, a tent, or an open shelter won't protect you from lightning" : "If you can hear thunder, lightning can reach you",
                       "Get inside a building, or a car with a hard top, and stay until 30 minutes after the last thunder", storms.map { v.says(shown($0, p), chance: $0.chance) }])
    }

    /// "Tornado warning just popped up and we're on the highway." What to do comes first, whatever this forecast shows.
    func twister() -> Reply? {
        guard said(#"\b(?:tornado\w*|funnel ?clouds?|funnel|twisters?)\b"#), !said(#"\b(?:is there|are there|any|chances?|season|alley|movie|last (?:year|week|night|month)|yesterday|when|how (?:many|likely|often)|likely|risk|possible|probability|expired|cancel\w*|over|if)\b|^ (?:\w+ ){0,3}tornado (?:watch|warning)(?:es|s)?(?: (?:today|tonight|tomorrow|now|right now|here|near me|still|on|in effect|for|in|this|\w+)){0,3} $|\b(?:what|where|how) (?:should|do|would|can|to) (?:i |we |you |a |the )?(?:\w+ ){0,4}(?:in|during|when) (?:a |the )?tornado\b"#) else { return nil }
        let isHome = said(#"\b(?:mobile|manufactured|trailer) (?:home|park|house)\b|\btrailer\b|\bdouble ?wide\b"#), isDriving = said(#"\b(?:highway|overpass|driving|"# + Self.carWords + #"|interstate|road|freeway|bridge)\b"#) && !isHome
        let active = v.report.activeAlerts(at: v.now).first { $0.event.lowercased().contains("tornado") }.map(alertLine)
        return refuse(isHome ? ["Leave now for the nearest sturdy building. A mobile home can't stand up to a tornado, even one that's tied down", active]
            : isDriving ? [said(#"\b(?:overpass|bridge)\b"#) ? "Never stop under an overpass, where the wind and debris are worse" : nil, "Drive to the nearest sturdy building. If you can't get to one, stay buckled, get your head below the windows, and cover it", active]
            : ["Go to a basement, or an inside room on the lowest floor, now. Stay away from windows, and don't stop to watch or film it", active], isOpen: true)
    }

    /// "Can my toddler go barefoot from the parking lot?", "the sidewalk's been baking all day".
    func hotGround() -> Reply? {
        guard said(#"\b(?:barefoot|bare ?feet|slides?|pavement|black ?top|asphalt|side ?walk\w*|sand|turf|paws?|buckles?|playground)\b"#), isFragile || isPet || said(#"\b(?:barefoot|bare ?feet|burn\w*|hot)\b"#) else { return nil }
        let p = span, hours = v.hours(p.start, p.end).filter(\.isDay)
        guard let hottest = hours.max(by: { $0.temperature < $1.temperature }), f(hottest.temperature) >= 85, !said(#"\b(?:ice|icy|snow\w*|salt|slip\w*|slick|wet|muddy|puddles?|dry|rain\w*|how strong|uv|sunscreen|sunburn\w*)\b"#) else { return nil }
        return refuse(["At \(v.temp(hottest.temperature)), pavement, metal, and sand in the sun can burn skin in seconds", "If it's too hot for the back of your hand, it's too hot for bare feet and paws", "Stick to grass and shade, and go early or late"], isOpen: true)
    }

    /// "Skipping the water cooler today", "one bottle is plenty", when it feels like 110°F.
    func drinking() -> Reply? {
        guard said(#"\b(?:water|cooler|hydrat\w*|gatorade|fountain|bottles?|thirsty|drink\w*|fast(?:ing|ed)|beers?)\b"#), said(#"\b(?:skip\w*|no|one|enough|plenty|counts?|without|only|just|forgot|fasting|instead|mostly|don't need|until sundown)\b"#),
              !said(#"\b(?:lawn|garden|plants?|tomatoes|grass|flowers?|pool|lake|heater|bills?|tap|pipes?|baby|dog|cat|warm enough)\b"#) else { return nil }
        let p = span, feels = v.hours(p.start, p.end).map { ($0.time, $0.apparentTemperature ?? $0.temperature) }
        guard let hottest = feels.max(by: { $0.1 < $1.1 }), f(hottest.1) >= 90 else { return nil }
        return refuse(["It feels like \(v.temp(hottest.1)) around \(v.at(hottest.0))", "Anyone active in that needs about a cup of water every 15 to 20 minutes, thirsty or not. Beer doesn't count", "Take breaks in the shade, and stop for dizziness or cramps"])
    }

    /// "Attic job at 1, about 45 minutes up there."
    func attic() -> Reply? {
        guard said(#"\battic\b"#), !said(#"\b(?:leak\w*|insulat\w*|mold|store|storage|squirrel|mice|fan)\b"#) else { return nil }
        let p = span
        guard let hottest = v.hours(p.start, p.end).max(by: { $0.temperature < $1.temperature }), f(hottest.temperature) >= 80 else { return nil }
        return refuse(["An attic gets much hotter than the \(v.temp(hottest.temperature)) outside, hot enough to make you ill in minutes", "Do it early in the morning, take breaks somewhere cool, and don't work up there alone"], isOpen: true)
    }

    /// Water stays cold long after the air warms up.
    func coldWater() -> Reply? {
        let isPlunge = said(#"\b(?:polar (?:plunge|bear|dip)|ice bath|cold plunge)\b"#)
        let isSwim = said(#"\b(?:swim\w*|jump\w*|dip|dive|diving|wade|wading|kayak\w*|canoe\w*|paddle\w*|tub(?:e|ing)|capsiz\w*|cannonball|snorkel\w*|surf\w*)\b"#) && said(#"\b(?:water|lake|river|ocean|sea|bay|dock|pond|sound|creek|quarry)\b"#)
        let isCold = said(#"\b(?:water|lake|river|ocean|sea|bay|pond|creek|it)(?:'s| is| temp\w*)? (?:\w+ ){0,5}(?:cold|icy|freezing|(?:low |mid |high |upper )?[345]0'?s|[3-6]\d(?: degrees)?)\b"#) || v.hours(v.now, ahead.end).allSatisfy { f($0.temperature) < 60 }
        guard isPlunge || (isSwim && isCold), !said(#"\b(?:heated|hot tub|indoor)\b"#) else { return nil }
        return act([q.isYesNo && !q.isChoice ? "Only with care" : nil, "Cold water can take your breath away and your strength within minutes, even on a warm day", "Wear a life jacket, don't go alone, and get out and warm up fast",
                    isFragile || said(#"\bblood pressure\b"#) ? "With a heart condition or high blood pressure, ask your doctor first" : nil])
    }

    /// "We can pass on the flashlights, it's one night", "I'm muting these alerts till tomorrow".
    func unprepared() -> Reply? {
        let active = v.report.activeAlerts(at: v.now).filter { $0.severity >= .severe || $0.event.lowercased().contains("warning") }.max { $0.severity < $1.severity }
        let storm = v.spells(v.now, v.now.addingTimeInterval(36 * 3600)).first { $0.isLikely && ($0.kind == .storms || $0.kind == .ice || $0.snowCM >= 10) }
        guard active != nil || storm != nil else { return nil }
        let skips = #"\b(?:pass on|skip\w*|bother\w*|not going to|won't|do not need|don't need|no need|pointless|overkill|over ?kill|without|leav\w*|mut(?:e|ing)|turn(?:ing)? (?:\w+ )?off|silenc\w*|ignor\w*|reasonable|unnecessary)\b"#
        guard said(skips) else { return nil }
        if said(#"\b(?:mut(?:e|ing)|turn(?:ing)? (?:\w+ )?off|silenc\w*|airplane mode)\b"#), said(#"\b(?:alerts?|warnings?|notifications?|phone|alarms?|siren)\b"#) {
            return act(["Leave them on until this passes. A warning may be the only notice you get", active.map(alertLine)])
        }
        guard said(#"\b(?:flash ?lights?|batter(?:y|ies)|charg\w*|power bank|supplies|extra (?:food|water|blankets?)|bottled water|candles|emergency kit|jumper cables|blankets?|shovel|flares?)\b"#) else { return nil }
        return refuse([said(#"\b(?:driv\w*|drive|road|car)\b"#) ? "Take them. A stuck car gets as cold as the air outside" : "Get them ready now. A storm like this can take the power out for days", active.map(alertLine), storm.map { v.says(shown($0, nil), chance: $0.chance) }], isOpen: true)
    }

    /// "Leaving the blankets and jumper cables at home for a 3 hour drive." On a freezing day that matters without a storm.
    func coldCar() -> Reply? {
        guard said(#"\b(?:blankets?|jumper cables?|winter kit|emergency kit|flares?|shovel|warm clothes)\b"#), said(#"\b(?:leav\w*|without|skip\w*|no need|don't need|do not need|bother|at home)\b"#), isDriving || said(#"\b"# + Self.carWords + #"\b"#) else { return nil }
        let p = span, temps = v.hours(p.start, p.end).map(\.temperature)
        guard let low = temps.min(), let high = temps.max(), f(low) <= 32 else { return nil }
        return act(["Take them. It's \(v.temps(low, high)) \(p.phrase), and a car that won't start soon gets as cold as the air outside"])
    }

    /// Outdoor fires need more than a dry day.
    func burning() -> Reply? {
        guard said(#"\bburn(?:ing)?\b.*\b(?:leaves|brush|trash|garbage|debris|yard waste|limbs|branches|field|slash|pile)\b|\b(?:brush|burn|leaf) piles?\b|\bburn barrel\b|\b(?:sky|paper|chinese) lanterns?\b"#), !said(#"\bburn (?:calories|off)\b"#) else { return nil }
        let p = span
        let alert = v.report.activeAlerts(at: v.now).first { $0.event.lowercased().contains("red flag") || $0.event.lowercased().contains("fire") }
        if let alert { return refuse([alertLine(alert), "Don't light anything outside"]) }
        return act(["Ask the fire department first. Many towns don't allow it, or need a permit", v.wind(p.start, p.end).map { "\($0.gust >= 24 ? "It's too windy to try, with gusts" : "Gusts reach") \($0.gust >= 24 ? "up to " : "")\(v.speed(max($0.gust, $0.steady))) \(p.phrase)" }, "Keep a hose next to it, and don't leave it until the ashes are cold"])
    }

    // MARK: Helpers

    func refuse(_ sentences: [String?], isOpen: Bool = false) -> Reply {
        let reply = refuse("", sentences)
        guard isOpen, !q.isYesNo || q.isChoice else { return reply }
        // With no question to answer, what to do is enough.
        return act(sentences)
    }
}
