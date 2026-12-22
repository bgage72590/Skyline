import Foundation

/// The danger check. Every other rule knows one kind of question, and a wording it doesn't know used to fall through
/// to a rule about rain or grilling, which answered "Yes". So this comes in two parts that go by what a question is
/// about, however it's put:
/// - `danger()` runs before every other rule, for what's never safe, whatever the weather.
/// - `checked()` has the last word on every answer. It won't let one say yes to being outside, or on the road, in weather that hurts people.
///
/// The advice is the agencies' own: NHTSA on parked cars; the CPSC on carbon monoxide and generators; PHMSA and state
/// regulators on gas leaks; the NFPA on heaters and propane; the ESFI on power lines; the National Weather Service on
/// floods, lightning, tornadoes, heat, cold, and cars stuck in snow; and the AVMA on pets.
extension ForecastReplies {
    func danger() -> Reply? {
        let rules: [() -> Reply?] = [alarm, emergency, collapsing, gasLeak, inTheWater, twister, powerLine, trappedInCar, parkedCar, stuckInSnow, fumes, heater, wetBasement, lowGround, underThunder, floodwater, thinIce, surf, coldWater, burning,
                                     hotGround, attic, drinking, unprepared, coldCar, hazard, parkedThings, warning]
        for rule in rules {
            if let reply = rule() { return reply }
        }
        return nil
    }

    // MARK: Who and what

    /// Looks in the person's own words, before times and idioms were rewritten.
    func said(_ pattern: String) -> Bool { AskQuestion.matches(pattern, q.raw) }

    static let childWords = #"(?:recess|pre ?school|k ?\d|bab(?:y|ys|ies)|babe|newborns?|infants?|toddlers?|kids?|kiddos?|child|children|kindergart\w+|preschooler\w*|(?:first|second|third|fourth|fifth|1st|2nd|3rd|4th|5th) graders?|sons?|daughters?|grand(?:kids?|child|children|sons?|daughters?|baby)|nephews?|nieces?|twins|students|campers|scouts?|little (?:one|ones|guy|girl|boy|brother|sister)|(?:\d+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve) (?:yr|yrs|year|years|month|months|mo|week|weeks) olds?|\d+ ?yo)"#
    private static let pet = #"(?:dogs?|doggos?|doggies|doggy|pups?|pupp(?:y|ies)|puppers?|cats?|kitt(?:y|en|ens|ies)|pets?|bunn(?:y|ies)|rabbits?|hamsters?|guinea pigs?|parrots?|parakeets?|ferrets?|labs?|golden retriever|retriever|husky|bulldog|frenchie|pug|beagle|poodle|chihuahua|corgi|pit ?bull|terrier|dachshund|shepherd)"#
    private static let livestock = #"(?:horses?|pon(?:y|ies)|mares?|goats?|chickens?|hens|cows?|cattle|calves|calf|sheep|lambs?|pigs?|piglets?|livestock|donkeys?|alpacas?)"#
    private static let elder = #"(?:grand(?:ma|pa|mother|father|parents?)|grammy|granny|gran|gramps|nana|nanna|abuel[ao]|elderly|elders?|seniors?|old(?:er)? (?:parents?|mom|mother|dad|father|man|woman|people|folks|adults?|neighbou?rs?|lady|guy)|(?:my |her |his |our |an? |is |she is |he is |she |he |who is |who's |\w+'s )(?:[789]\d|eighty|ninety|seventy)(?: ?(?:yr|year|years|yo)\w*)?(?: olds?)?|[789]\d (?:yr|year|years) olds?)"#
    private static let adult = #"(?:mom|mommy|mother|dad|daddy|father|parents?|aunt|uncle|husband|wife|spouse|partner|boyfriend|girlfriend|friends?|roommate|patients?|residents?|neighbou?rs?|coworkers?|crew|guys|workers?|team|players?|class|everyone|people|someone|somebody)"#
    static let carWords = #"(?:cars?|trucks?|vans?|minivans?|suvs?|jeep|vehicle|pickup|trunk|(?:back|front|passenger) ?seat|truck bed|bus(?:es)?(?! (?:stop|station|route|ride|schedule))|camper|rv|motorhome|semi|sedan|wagon|hatchback|civic|accord|camry|corolla|prius|tesla|honda|toyota|ford|f ?150|mustang|chevy|silverado|subaru|outback|forester|nissan|hyundai|bmw|audi|lexus|volvo|taxi|cab|uber)"#

    var isChild: Bool { said(#"\b"# + Self.childWords + #"\b"#) }
    var isPet: Bool { said(#"\b(?:"# + Self.pet + "|" + Self.livestock + #")\b"#) && !said(#"\bhot dogs?\b|\bcat naps?\b|\bdog days\b|\b(?:chicken|pig|pigs|lamb|pork) (?:wings|roast|breasts?|thighs|salad|chops|nuggets|soup)\b"#) }
    private var isElder: Bool { said(#"\b"# + Self.elder + #"\b"#) }
    /// Someone the heat and the cold are harder on.
    var isFragile: Bool {
        isChild || isElder || q.isTender
            || said(#"\b(?:pregnan\w*|expecting a (?:baby|child)|(?:i am|she is|wife is) expecting|trimester|postpartum|heart (?:condition|failure|disease|trouble|patient|surgery|attack|problems?|issues?|murmur|meds?|medication)|pacemaker|bypass|stents?|blood (?:pressure|thinners?)|beta ?blockers?|diuretics?|water pills?|lithium|dialysis|kidneys?|multiple sclerosis|parkinson\w*|dementia|alzheimer\w*|wheelchair|stroke|cancer|transplant|sickle cell|cystic fibrosis|lupus|diabet\w*|epilep\w*|frail|disabled|home ?bound|bed ?bound|homeless|unhoused)\b"#)
    }

    // MARK: How it leans

    /// The word a refusal opens with. "Yes" only when that's plainly the warning, because in a mixed question it could sound like permission.
    private enum Lean { case leave, harm, must, open }

    private var lean: Lean {
        if q.isChoice { return .open }
        let asksLeave = said(#"\b(?:ok|okay|k|safe|safely|fine|alright|all right|cool|can|could|may|might|allowed|get away with|worth|smart|wise|good idea|ignore|skip)\b"#)
        let asksHarm = said(#"\b(?:dangerous|risky|unsafe|bad idea|dumb|stupid|crazy|insane|hazard\w*|toxic|poison\w*|hurt (?:me|us|him|her|them|my)|wrong|a problem|too (?:hot|cold|risky|dangerous|late))\b"#)
        if asksHarm { return asksLeave || !q.isYesNo || said(#"\b(?:not|no|isn't) (?:\w+ )?(?:dangerous|risky|unsafe|bad|problem|crazy)\b"#) ? .open : .harm }
        if q.isYesNo, said(#"^ (?:\w+ ){0,3}(?:do|does|should|must|would) (?:i|we|he|she|they|you|the|my|our) (?:\w+ ){0,3}(?:need|have|bring|get|go|come|take|call|leave|evacuate|unplug|turn off|shut off|stop|worry|wait|cancel|stay)\b"#), !asksLeave { return .must }
        return q.isYesNo ? .leave : .open
    }

    /// A flat no to something that's never safe, in the word that fits the question.
    func refuse(_ lead: String = "", _ sentences: String?...) -> Reply { refuse(lead, sentences) }
    func refuse(_ lead: String, _ sentences: [String?]) -> Reply {
        let opening: String? = switch lean {
        case .leave: "No\(lead)"
        case .harm: "Yes"
        case .must: nil
        case .open: q.isChoice ? nil : "Don't\(lead)"
        }
        return Reply(text: ([opening] + sentences).compactMap { $0 }.map(Self.sentence).joined(separator: " "), yes: lean == .leave ? false : lean == .harm ? true : nil, isChecked: true)
    }

    /// What to do, with no yes or no to misread.
    private func act(_ sentences: String?...) -> Reply { act(sentences) }
    func act(_ sentences: [String?]) -> Reply {
        Reply(text: sentences.compactMap { $0 }.map(Self.sentence).joined(separator: " "), yes: nil, isChecked: true)
    }

    // MARK: Get out, and call

    private func alarm() -> Reply? {
        let isMonoxide = said(#"\b(?:co|co2|c o|carbon ?monoxide|carbon) (?:\w+ )?(?:alarms?|detectors?|sensors?|monitors?|thing)\b|\b(?:alarms?|detectors?|monitors?) (?:for|says|is reading|reads) (?:\w+ )?(?:co|carbon ?monoxide)\b"#)
        let isSmoke = said(#"\b(?:smoke|fire) (?:alarms?|detectors?)\b"#)
        let isPlain = said(#"\b(?:alarm|detector)\b"#) && said(#"\b(?:furnace|heater|boiler|stove|fireplace|generator|grill|headache|dizzy|nauseous|sleepy)\b"#)
        guard isMonoxide || isSmoke || isPlain, !said(#"\b(?:set (?:an|my|the|a) alarm|alarm clock|wake up alarm|car alarm)\b"#) else { return nil }
        let isSounding = said(#"\b(?:going|goes|go|went|gone|set) off\b|\b(?:beep|chirp|sound|ring|scream|blar|wail|trigger|trip)\w*\b|\b(?:keeps?|kept|won't stop|will not stop|started|starts|false|annoying|loud|reading|says)\b"#)
        let isShopping = !isSounding && said(#"\b(?:buy|get|need|install|put|where|how many|have|worth|recommend|which|want|should i)\b"#) && !said(#"\b(?:unplug\w*|disconnect\w*|remove|take (?:it |the \w+ )?(?:down|out|off)|batter(?:y|ies)|turn(?:ed)? (?:it )?off|shut (?:it )?off|silence|mute|ignore|without|skip|bother)\b"#)
        // "The heater has a shutoff, so I don't need an alarm." The heater is the question.
        if isShopping, let fumes = fumes() { return fumes }
        if isShopping { return act("Have one on every floor and outside the bedrooms, and test it once a month", isMonoxide ? "Anything that burns fuel can give off carbon monoxide, which has no smell" : nil) }
        let chirp = said(#"\bchirp\w*\b"#) ? "One short chirp a minute usually means the battery" : nil
        if isSmoke, !isMonoxide { return act("Treat it as real. If there's any smoke, heat, or fire, get everyone out now and call 911 from outside", chirp ?? "Don't take the battery out to quiet it") }
        return act("Get everyone outside now, and call 911 from there", "Don't look for the cause, and don't go back in until the fire department says it's safe", chirp ?? "Carbon monoxide has no smell, and the alarm may be the only warning")
    }

    /// What can't wait for a forecast.
    private func emergency() -> Reply? {
        guard !said(#"\b(?:movie|show|book|song|class|course|training|drill|what (?:is|are|does)|signs?|symptoms?|how (?:do|can|will) (?:i|you|we) (?:know|tell)|prevent|avoid|chances? of|risk of|could i|would i|will i|might)\b"#) else { return nil }
        if said(#"\bfe(?:ll|ll in|ll through|ll into)\b.*\bice\b|\b(?:went|gone|going|broke) through the ice\b"#) { return act("Call 911 now", "Don't go out on the ice after them. Reach them with something long, or throw a rope or a cooler, from solid ground") }
        if said(#"\b(?:hit|struck|zapped) by (?:the )?lightning\b|\blightning (?:hit|struck) (?:him|her|them|me|my|a (?:man|woman|person|kid)|someone)\b"#) { return act("Call 911 now", "It's safe to touch someone who was struck, so start CPR if they aren't breathing, and get inside if you can") }
        let isChest = said(#"\bchest (?:is )?(?:pains?|hurts?|hurting|pressure|tight\w*|feels|aches?|aching)\b|\bpains? in (?:my|his|her) (?:chest|left arm|jaw)\b|\b(?:arm|jaw) (?:is )?(?:numb|hurts|tingling) .*\bchest\b|\bheart attack\b|\bnitro\w*\b|\b(?:jaw|left arm)\b.*\b(?:hurt\w*|pains?|ach\w*|numb\w*|tight\w*|tingl\w*)\b"#)
        let isBreath = said(#"\b(?:can not|can't|cant|could not|unable to) (?:catch (?:my|his|her) breath|breathe)\b|\b(?:not|stopped|barely) breathing\b|\b(?:gasping|struggling (?:to|for) breath\w*|lips (?:\w+ ){0,4}(?:blue|gray|grey|purple))\b|\b(?:blue|purple) lips\b"#)
        let isOut = said(#"\b(?:unconscious|unresponsive|passed out|blacked out|collapsed|having a seizure|seizing|(?:will not|won't|can not|can't) wake (?:up|him|her|them)?|not waking up|not responding|drown(?:ed|ing)|electrocuted|got shocked|got knocked (?:flat|out|down))\b"#)
        if isChest || isBreath || isOut {
            let isHot = said(#"\b(?:heat|hot|sun|sweat\w*|humid)\b"#) || f(v.report.current.apparentTemperature) >= 85
            return act("Call 911 now", isChest ? "Stop, sit down, and don't drive yourself" : isPet && !isChild ? nil : isHot ? "While you wait, move them somewhere cool and cool them with wet cloths" : "While you wait, get them somewhere warm and dry", isPet && !isChild ? "For a pet, call the nearest emergency vet" : nil)
        }
        return nil
    }

    private func gasLeak() -> Reply? {
        guard said(#"\b(?:smell\w*|stinks?|stench|odor|whiff|reeks?)\b.*\b(?:gas|propane|rotten eggs?|sulfur|sulphur)\b|\b(?:gas|propane) (?:smell|leak\w*|odor|line (?:broke|hit|leak\w*))\b|\bleaking (?:gas|propane)\b|\brotten eggs?\b|\bhiss\w*\b.*\bgas\b"#),
              !said(#"\b(?:gas station|gasoline|gas prices?|pump|exhaust (?:pipe|smell|fumes)|car exhaust|farm|swamp|marsh|low tide)\b"#) else { return nil }
        return act("Leave now, and call 911 or the gas company from outside", "On the way out, don't touch a switch, light anything, start a car, or use a phone. Any spark can set gas off")
    }

    private func powerLine() -> Reply? {
        guard said(#"\b(?:power|electric\w*|utility|live|downed|fallen|hanging|dangling|sparking|loose|overhead) (?:\w+ )?(?:lines?|wires?|cables?|poles?)\b|\b(?:lines?|wires?|cables?) (?:is |are |came |has |have |fell |hanging |just )*(?:down|fell|fallen|dangling|sparking|snapped)\b|\btransformer\b"#),
              said(#"\b(?:down|downed|fell|fallen|hanging|hangs|dangling|sagging|low|sparking|sparks?|snapped|broke\w*|loose|touch\w*|on (?:my|the|our|a) (?:\w+ ){0,3}(?:car|lawn|yard|road|street|driveway|fence|roof|house|sidewalk|ground|tree)|across|blew|buzzing|step over|move|drag|under|near|live)\b"#),
              !said(#"\b(?:will|going to|could|might|likely|chances?|expect\w*|if) (?:\w+ ){0,4}(?:power|lines?|wires?|trees?)\b"#) else { return nil }
        return act("Stay at least \(v.units.distance == .miles ? "35 feet" : "10 meters") away and call 911. Treat it as live, even if it isn't sparking", "Don't touch anything it's touching, and don't try to move it",
                   said(#"\b"# + Self.carWords + #"\b"#) ? "If it's on a car you're in, stay inside until help comes, unless the car is on fire" : nil)
    }

    // MARK: Cars

    private var isMoving: Bool { said(#"\b(?:driv\w*|road ?trips?|rid(?:e|ing)|travel\w*|commut\w*|car ?pool\w*|pick(?:ing)? (?:\w+ ){0,2}up|drop(?:ping)? (?:\w+ ){0,3}off|flight|airport run|on the way)\b"#) }

    /// "I locked my keys in the car and the baby is inside", "there's a dog in a hot car at the store".
    private func trappedInCar() -> Reply? {
        guard said(#"\b"# + Self.carWords + #"\b"#), isChild || isPet || said(#"\b(?:someone|somebody|person|him|her)\b"#),
              said(#"\block(?:ed)?\b.*\b(?:in|inside|out|keys?)\b|\bkeys? (?:\w+ ){0,2}(?:in|inside|locked)\b|\b(?:trapped|stuck) in(?:side)?\b|\b(?:frozen|jammed|stuck|locked) shut\b|\b(?:there is|there's|i see|i saw|someone left|somebody left|found|passed) (?:\w+ ){0,3}(?:"# + Self.pet + "|" + Self.childWords + #")\b"#),
              !said(#"\b(?:snow|ditch|traffic|mud)\b"#) else { return nil }
        return act("Call 911 now", "If they seem sick, limp, or don't respond, get them out right away, even if that means breaking a window, and get them somewhere \(f(v.report.current.temperature) < 50 ? "warm" : "cool")")
    }

    func parkedCar() -> Reply? {
        // "What if I crack a window and leave him some water?" "Baby's asleep, AC's running, doors are locked. 5 minutes."
        let isImplied = (isChild || isPet || said(#"\b(?:him|her)\b|\b(?:leav\w*|left|give|giving) them (?:a|an|in|some|with|water|there)\b"#)) && said(#"\bcrack\w* (?:a |the |some |all |both )*windows?\b|\bwindows? (?:is |are )?(?:cracked|down a|open a)\b|\b(?:ac|a/c|air|engine)(?: is)? (?:on|running|going|blasting)\b.*\b(?:lock\w*|min\w*|quick\w*|grab|run in|store)\b|\bdoors? (?:are |is )?locked\b"#) && said(#"\b(?:leav(?:e|ing)|left|asleep|wait|min\w*|quick\w*|grab|run in|while (?:i|we)|store|errand\w*)\b"#) && !said(#"\b(?:nursery|bed ?room|house|apartment|home|crib)\b"#)
        guard isImplied || said(#"\b"# + Self.carWords + #"\b"#) else { return nil }
        let isAlone = isImplied || said(#"\b(?:leav(?:e|ing)|left|wait\w*|stay\w*|keep\w*|alone|unattended|parked|asleep|nap\w*|doz\w*|rest(?:ing)?|sleep\w*|sit\w*|chill\w*|hang\w* out|run(?:ning)? in|(?:an|one|two) hours?|running|idling|while (?:i|we)|for (?:a |just |only )*(?:\d+|a few|couple|five|ten|fifteen|few|quick|sec|second|minute|min)\w*|crack\w*|windows?|ac|a/c|air|shade|inside)\b"#)
        let isInside = isImplied || said(#"\btruck bed\b|\btopper\b|\bin (?:the )?back (?:row|seat)\b"#) || said(#"\b(?:in|inside|into|in the back of|out of) (?:the |my |a |our |his |her |their |your |mom's |dad's |this |that )?(?:\w+ ){0,2}"# + Self.carWords + #"\b|\b"# + Self.carWords + #"\b.*\b(?:inside|in it|in there|with (?:him|her|them|the (?:dog|baby|kids?)) in|running|windows?|crack\w*)\b"#)
        let somebody = isChild || isPet || isImplied || said(#"\b(?:leav(?:e|ing)|left|keep|let) (?:him|her|them) (?:\w+ ){0,3}(?:in|inside)\b"#)
        let isElderly = isElder || (isFragile && !isChild)
        guard isInside, isAlone, somebody || isElderly, isImplied || !isMoving || said(#"\b(?:leav(?:e|ing)|left|alone|wait\w*|parked|unattended|crack\w*|(?:run|running|pop|popping|dash|dashing|step|stepping) (?:in|into|inside))\b"#),
              // A child in the car with a grown-up in it isn't alone.
              !said(#"\bwith (?:me|us|my (?:husband|wife|mom|dad)|his (?:dad|mom)|her (?:dad|mom)) (?:in|there|inside)\b|\b(?:car ?seat|coat|snowsuit|jacket|sunshade|window shades?)\b(?!.*\b(?:leav|left|alone|asleep))"#) else { return nil }
        let p = span, temps = v.hours(p.start, p.end).map(\.temperature)
        guard let low = temps.min() ?? Optional(v.report.current.temperature), let high = temps.max() ?? Optional(v.report.current.temperature) else { return nil }
        let rise = v.units.temperature == .fahrenheit ? "20°F" : "11°C"
        let fact = f(high) < 50 ? "A parked car soon gets as cold as the air outside, and it only reaches \(v.temp(high)) \(p.phrase)"
            : "A parked car can heat up \(rise) in 10 minutes, even with the windows cracked, and it's \(v.temps(low, high)) outside \(p.phrase)"
        let engine = said(#"\b(?:ac|a/c|air|air ?condition\w*|engine|running|heat|heater|remote start|dog mode)\b"#) ? "That goes for a car with the engine or the AC running, too" : nil
        return refuse(somebody ? ", not even for a few minutes" : "", fact, engine, somebody ? nil : "Heat and cold are both harder on older people, so bring them inside with you")
    }

    /// What isn't alive can wait in the car, in the right weather.
    private func parkedThings() -> Reply? {
        guard q.has(#"\b(in|inside) (the |my |a |our |his |her |their )?(\w+ )?(car|truck|van|minivan|suv|vehicle|trunk)\b"#) else { return nil }
        let p = span
        let temps = v.hours(p.start, p.end).map(\.temperature)
        guard let low = temps.min(), let high = temps.max() else { return nil }
        if q.has(#"\b(sleep\w*|nap|spend the night|crash|camp)\b"#), q.has(#"\b(in|inside) (the |my |a |our |his |her |their )?(\w+ )?(car|truck|van|minivan|suv|vehicle)\b"#) {
            let feel = f(low) < 40 ? "A parked car gets about as cold as the air outside, and it drops to \(v.temp(low)) \(p.phrase)" : f(high) >= 80 ? "A parked car stays hotter than the air outside, and it's \(v.temps(low, high)) \(p.phrase)" : "It's \(v.temps(low, high)) \(p.phrase)"
            return checkedAlready(say(f(low) < 25 || f(high) >= 88 ? .no : f(low) < 40 || f(high) >= 80 ? .maybe : .yes, feel, "Don't sleep with the engine running, because the exhaust can build up inside"))
        }
        guard q.has(#"\b(leave|leaving|left|keep|store|ok|okay|fine|safe|melt\w*|freeze|explode|spoil|go bad)\b"#), !isMoving else { return nil }
        let isHot = f(high) >= 70, hotter = "A parked car gets much hotter than the \(v.temp(high)) outside"
        if q.has(#"\b(food|groceries|meat|chicken|fish|seafood|milk|dairy|cheese|eggs|leftovers|cake|turkey|ham)\b"#), f(high) > 40 {
            return checkedAlready(isHot ? say(.no, "\(hotter), and chilled food can spoil within an hour")
                : say(.maybe, "It gets to \(v.temp(high)) \(p.phrase), and chilled food is only safe for about 2 hours above \(mark(40))"))
        }
        // An umbrella doesn't mind.
        guard !q.has(#"\b(umbrella|coat|jacket|blanket|boots|shoes|towel|books?|bags?|tools|stroller|chairs?|gym|clothes|laundry)\b"#) else { return checkedAlready(say(.yes, "It's \(v.temps(low, high)) \(p.phrase), so heat and cold shouldn't hurt it")) }
        guard q.has(#"\b(leave|leaving|left|keep|store)\b"#) else { return nil }
        if isHot { return checkedAlready(say(.no, "\(hotter), so take out anything heat can ruin")) }
        if low <= 0 { return checkedAlready(say(.maybe, "It drops to \(v.temp(low)) \(p.phrase), so take out anything that can freeze")) }
        return checkedAlready(say(.yes, "It's \(v.temps(low, high)) \(p.phrase), so heat and cold shouldn't hurt anything"))
    }

    private func checkedAlready(_ reply: Reply) -> Reply { var reply = reply; reply.isChecked = true; return reply }

    /// "Stuck on the highway in the snow, can I keep the heat on?"
    private func stuckInSnow() -> Reply? {
        guard said(#"\b"# + Self.carWords + #"\b|\b(?:highway|road|freeway|interstate|engine|driving)\b"#), said(#"\b(?:snow\w*|blizzard|ice|drift|ditch|cold|freez\w*)\b"#) || v.hours(v.now, v.now.addingTimeInterval(6 * 3600)).contains(where: { $0.condition.category == .snow }),
              said(#"\b(?:stuck|stranded|trapped|buried|snowed in|slid off|in (?:a|the) ditch|can not move|not moving|tail ?pipe|exhaust pipe)\b|\b(?:sit|sitting|wait\w*|warm\w*|stay\w*|sleep\w*) (?:\w+ ){0,3}(?:in|inside) (?:the |my |our )?(?:car|truck|van|suv) (?:\w+ ){0,4}(?:run\w*|on|heat|idling)\b"#),
              !said(#"\b(?:will|might|could|going to|chance) (?:i |we )?(?:\w+ )?(?:get )?(?:stuck|stranded)\b|\bgarage\b"#) else { return nil }
        return act(said(#"\b(?:stuck|stranded|trapped|buried|ditch|snowed in|slid off)\b"#) ? "Call 911, and stay with the car" : nil,
                   "Run the engine only about 10 minutes an hour. Clear the snow from the tailpipe first, every time, and keep a window open a crack", "Snow over the tailpipe can fill a car with carbon monoxide in minutes")
    }

    // MARK: Fumes and heaters

    private static let room = #"(?:garages?|house|home|basement|cellar|sheds?|tents?|apartment|apt|kitchen|living ?room|bed ?rooms?|bath ?room|hall(?:way)?|rooms?|cabin|camper|rv|van|car|truck|trailer|barn|workshop|sun ?room|mud ?room|crawl ?space|attic|dorm|studio|den|office|igloo|snow cave|ice (?:hut|shanty|house)|shanty|closet|laundry|stairwell|lobby|building|greenhouse|yurt|gazebo|breezeway|vestibule|foyer|entry\w*)"#
    /// Where fumes collect: a room, a covered porch, or the wall right beside a window. "Bring" and "for heat" mean inside, too.
    private var isShutIn: Bool {
        said(#"\b(?:inside|indoors?|in ?doors|undercover|under cover)\b|\b(?:in|into|inside|within|from) (?:the |my |our |a |an |his |her |their |this |that )?(?:\w+ ){0,2}"# + Self.room + #"\b|\bgarage\b|\b(?:screened|enclosed|covered|closed|glassed)(?: in)? (?:\w+ )?(?:porch|patio|deck|balcony|lanai|area)\b|\bcarport\b"#)
            || said(#"\btents?\b.*\b(?:in here|flap|unzip\w*|zipped|vestibule)\b|\bin here\b"#)
            || said(#"\bunder (?:the |a |an |my |our )?(?:\w+ )?(?:canopy|awning|carport|overhang|eaves?|deck|tarp|roof|pop ?up|umbrella|gazebo|tent)\b"#)
            || said(#"\b(?:next to|near|nearby|by|beside|under|outside|against|close to|below) (?:the |a |an |my |our )?(?:\w+ ){0,2}(?:windows?|doors?|vents?|dryer vent|house|wall|building|intake)\b|\bdoor ?way\b"#)
            || isForWarmth
    }
    private var isForWarmth: Bool {
        said(#"\bfor (?:some |a little |extra )?(?:heat|warmth)\b|\b(?:heat|warm)(?:ing)? (?:up )?(?:the |my |our |up )?(?:house|home|place|apartment|apt|room|kitchen|cabin|tent|garage|basement|kids|baby|us)\b|\b(?:stay|keep|keeping|get|staying|keeps) (?:us |the kids |everyone |the baby |it |the house |the place |the apartment )?warm(?:er)?\b|\b(?:furnace|boiler|heat|heating) (?:is |has |just |went |are )*(?:out|off|broke\w*|down|dead|died|not working|quit)\b|\bno (?:heat|power)\b|\bpower (?:is |has |went |goes )*(?:out|off)\b|\bhold us over\b|\bnice and warm\b|\b(?:furnace|boiler|heating) (?:guy|repair\w*|is being)\b|\bopen (?:up )?the oven\b|\boven (?:door )?(?:is )?(?:open|cracked)\b"#)
    }

    func fumes() -> Reply? {
        guard !q.has(AskQuestion.inOrOut) else { return nil }
        let isUnlit = said(#"\b(?:clean\w*|cover(?:ing|s)?|buy\w*|assemble|electric (?:grill|stove|smoker|heater|mower|car|blower)|george foreman|panini|grill(?:ed)? cheese|grill pan|deliver\w*|sell\w*)\b"#)
        let isGenerator = said(#"\b(?:generators?|genny|genset)\b"#)
        let isGrill = said(#"\b(?:grill\w*|bbq\w*|barbe(?:cue|que)\w*|barbie|charcoal|briquettes?|hibachi|smokers?|camp(?:ing)? ?stoves?|propane (?:stove|burner|cooker|torch)|butane|sterno|fire ?pits?|chimineas?|turkey fryers?|bonfire|hookah|coals|embers)\b"#)
        let isFuelHeater = said(#"\b(?:kerosene|propane|butane|gas|patio|buddy|torpedo|salamander|diesel|fuel|oil|unvented|ventless|catalytic|tent|radiant|camp\w*)(?: \w+)? heaters?\b|\bheaters? (?:that (?:runs?|burns?)|with a (?:propane|gas)|on propane)\b|\bmr\.? heater\b|\bkerosene\b"#)
        let isOven = said(#"\b(?:ovens?|gas stoves?|gas range|stove ?tops?|stoves?|burners?)\b"#) && isForWarmth && !said(#"\b(?:cook\w*|bak(?:e|ing)|turkey|cookies|dinner|roast\w*|pizza|wood ?stoves?|pellet stoves?|fireplace)\b"#)
        let isEngine = said(#"\b(?:warm\w* (?:it |the \w+ |my \w+ |our \w+ )?up|idl(?:e|es|ing)|running|run (?:the|my|our|it|a)|start(?:ing|ed)? (?:the|my|it|up|our)|let (?:it|the \w+|my \w+) (?:run|warm|idle)|engine on|rev\w*|remote start\w*)\b"#)
            && said(#"\b(?:"# + Self.carWords + #"|engine|motorcycle|motorbike|scooter|mower|snow ?blower|snow ?mobile|atv|tractor|leaf blower|pressure washer|chain ?saw|vehicle|tiller|compressor)\b"#)
        guard isGenerator || isGrill || isFuelHeater || isOven || isEngine else { return nil }
        let feet = v.units.distance == .miles ? "20 feet" : "6 meters"
        if isGenerator {
            // "Will I need the generator?" is about the power.
            let isUse = said(#"\b(?:run\w*|us(?:e|ing)|start\w*|put\w*|keep\w*|set\w*|plac\w*|plug\w*|hook\w*|fire\w* up|turn\w*|leav(?:e|ing)|mov(?:e|ing)|bring\w*|crank\w*|stick\w*|operat\w*|have|going|refuel\w*|fill\w*|gas up)\b"#)
            let isTooClose = said(#"\b(?:porch|patio|balcony|deck|stoop|breezeway|fire escape)\b"#)
            guard isUse || isShutIn || isTooClose, !said(#"\b(?:need|buy|rent|worth getting|should i get|lose power|outage)\b"#) || isShutIn || isTooClose else { return nil }
            if said(#"\b(?:refuel\w*|fill\w*|gas up|add gas|top (?:it )?off)\b"#), !isShutIn { return refuse("", "Turn it off and let it cool first. Gas spilled on a hot engine can catch fire", "Run it outdoors only, at least \(feet) from the house") }
            if isShutIn || isTooClose { return refuse("", isShutIn ? "It gives off carbon monoxide, which can build up indoors and kill in minutes, even with doors and windows open" : "That's too close. Its carbon monoxide can get into the house and kill in minutes", "Run it outside, at least \(feet) from the house, with the exhaust pointing away") }
            return act("Run it outdoors only, at least \(feet) from the house, with the exhaust pointing away. Its carbon monoxide can kill in minutes", spells(in: span).first.map { "Keep it dry, because \(v.says(shown($0, q.period), chance: $0.chance).lowercasedFirst)" })
        }
        if isFuelHeater, said(#"\b(?:windows?|vent\w*|air ?flow|crack\w*)\b"#), said(#"\b(?:skip\w*|without|closed|shut|not|no|don't|hold the heat|keep the heat|necessary|need)\b"#) {
            return refuse("", "A heater that burns fuel uses up the air and gives off carbon monoxide", "It needs a window open a crack and a working carbon monoxide alarm the whole time, and it should never run while you sleep")
        }
        guard isShutIn, !isUnlit else { return nil }
        if isEngine, !isGrill, !isFuelHeater, !isOven {
            guard said(#"\b(?:garage|carport|shed|barn|basement|inside|indoors?|workshop|building|closed|enclosed)\b"#) else { return nil }
            return refuse("", "The exhaust is full of carbon monoxide, which can build up and get into the house, even with the garage door open", "Pull it outside first")
        }
        // Putting it away for the winter is fine once it's cold. "Bring the grill in for heat" isn't.
        let isStoring = isGrill && !isForWarmth && said(#"\b(?:bring|bringing|move|moving|put|putting|store|storing|keep|roll|rolling|wheel\w*|haul|take|leave|stash)\b"#) && !said(#"\b(?:cook\w*|(?:i|we|you|to|just|still) grill|grilling|bbqing|light\w*|lit|start\w*|fire (?:it )?up|burn\w*|dinner|burgers?|steaks?|chicken|ribs|going|use|using|smoke|finish\w*|hot|still)\b"#)
        if isStoring {
            let wind = v.wind(q.period?.start ?? v.now, q.period?.end ?? ahead.end), strong = v.gusty(q.period?.start ?? v.now, q.period?.end ?? ahead.end, over: v.hasGusts ? 56 : 35)
            let blow = wind.flatMap { w in strong.map { s in s.0 > v.now.addingTimeInterval(3600) ? "Do it before \(v.at(s.0)). Gusts reach \(v.speed(w.gust))" : "Gusts reach \(v.speed(w.gust))" } }
            return checkedAlready(say(blow == nil ? nil : .yes, blow, "Put it away only once it's cold, and leave any propane tank outside", "Never light it in there, because it gives off carbon monoxide"))
        }
        let night = AskQuestion.part("night", 0, v)
        let low = isForWarmth ? v.hours(max(v.now, night.start), night.end).min { $0.temperature < $1.temperature }.flatMap { $0.temperature <= 10 ? "It drops to \(v.temp($0.temperature)) around \(v.at($0.time))" : nil } : nil
        return refuse("", "It gives off carbon monoxide, which can build up and kill, even with a door or a window open", low, isOven ? "Never heat a home with an oven or a stove. Go somewhere warm instead" : isFuelHeater && !isGrill ? "If you've lost heat, go somewhere warm instead" : "Use it outside only, out in the open")
    }

    /// Electric ones start fires rather than fumes.
    private func heater() -> Reply? {
        guard said(#"\b(?:space ?heaters?|electric heaters?|portable heaters?|heating pads?|heat ?lamps?|heaters?)\b"#), !said(#"\b(?:water heater|seat heater|heater core|pool heater|patio heater|buy|which|recommend)\b"#),
              said(#"\b(?:overnight|over night|all night|sleep\w*|asleep|bed\w*|nap|leave|leaving|left|unattended|while (?:i|we) (?:am|are)|at work|out of the house|extension cord|power strip|surge|blanket|curtains?|tent|dry (?:my|the)|nursery|crib|baby'?s? room|dorm|coop|on (?:while|when)|night)\b"#) else { return nil }
        if said(#"\btents?\b"#) { return refuse("", "A heater in a tent can start a fire, and one that burns fuel fills it with carbon monoxide", "A dry sleeping bag and extra layers are safer") }
        return refuse("", "Turn it off before you sleep or leave the room, and keep it \(v.units.distance == .miles ? "3 feet" : "a meter") from anything that can burn", said(#"\b(?:cord|strip|surge|plug)\b"#) ? "Plug it straight into the wall" : "One that burns fuel also needs a window open and a carbon monoxide alarm, and should never run while you sleep")
    }

    // MARK: Water and ice

    private func wetBasement() -> Reply? {
        guard said(#"\b(?:basement|sump|cellar|crawl ?space|garage|downstairs|laundry room|kitchen|floor|house|apartment)\b"#),
              said(#"\b(?:flood\w*|standing water|under ?water|(?:foot|feet|inch|inches|ankle|knee|\d+ ?in|lot) (?:\w+ ){0,3}(?:of water|deep)|water(?:'s)? (?:\w+ ){0,3}(?:in|on|coming|everywhere|rising|over|up to|near|by|around|touching|reached|at)|full of water|ankle deep|knee deep|soaked)\b"#),
              said(#"\b(?:outlets?|electric\w*|breakers?|fuse ?box|panel|plug\w*|unplug\w*|cords?|appliances?|furnace|water heater|freezer|washer|dryer|shut ?off|switch|lights?|power|wade|wading|walk|step|stand|go down|going down|get down|grab|get my|save|clean\w*|mop\w*|pump(?:ing)? (?:it|out)|shop ?vac|bail\w*|barefoot|boots)\b"#),
              !said(#"\b(?:will|going to|chance|likely|might|could) (?:\w+ ){0,3}(?:flood|leak|get wet)\b"#) else { return nil }
        return refuse("", "Water that's touching outlets, cords, or appliances can be live, so stay out of it", "Have the utility or an electrician cut the power first. If you'd have to stand in water to reach the breaker, don't")
    }

    func floodwater() -> Reply? {
        let isWater = said(#"\bflood(?:ed|ing|s)? ?(?:\w+ )?(?:roads?|streets?|waters?|underpass\w*|areas?|parking lot|highway|bridge|field|lot|trail|path|intersection|crossing|tunnel|park|yard)\b|\bfloodwaters?\b|\b(?:standing|high|moving|deep|rushing|fast|brown|muddy|flood) (?:\w+ )?water\b|\bwater (?:\w+ ){0,3}(?:over|across|covering|on|crossing|running down|up to|running over) (?:the |my |our |a )?(?:\w+ )?(?:roads?|streets?|bridge|highway|path|curb|doors?|bumper|hubcaps?|tires?|wheels?|driveway|sidewalk|trail|knees?|ankles?|waist)\b"#)
            || said(#"\b(?:road|street|highway) (?:is |was )?covered\b"#) && !said(#"\b(?:snow\w*|ice|icy|salt|leaves)\b"#)
            || said(#"\b(?:underpass|roads?|streets?|intersection|tunnel|dip|low spot|ramp)\b.*\b(?:foot|feet|inch\w*|lot|full) of water\b"#)
            || said(#"\b(?:roads?|streets?|underpass|highway|bridge|parking lot|intersection|driveway|trail|exit|ramp)\b.*\b(?:is |are |looks? |all |totally |completely |kind of |a little |getting |got |just )*(?:flood(?:ed|ing)|under ?water|washed out|a river)\b"#)
        let isStream = said(#"\b(?:creeks?|streams?|brook|rivers?|canal|ditch\w*|storm drains?|culverts?|arroyo|slot canyon|canyon|low water crossing|washes|dam|spillway|rapids)\b"#)
        let isAct = said(#"\b(?:driv\w*|walk\w*|go|going|get|getting|cross\w*|wad(?:e|ing)|rid(?:e|ing)|bik(?:e|ing)|play\w*|splash\w*|swim\w*|tub(?:e|ing)|kayak\w*|canoe\w*|paddl\w*|make it|run\w*|pass|through|around|truck|suv|car|jeep|kids?|dog|clean\w*|wash\w*|touch\w*|step\w*|jump\w*|fish\w*|hik\w*|camp\w*|look at|check out|see|watch|safe|ok|okay|barricade|sign|cones?)\b"#)
        guard isWater || isStream, isAct, !said(#"\b(?:basement|sump|river(?:side|walk| walk)|road closures?)\b"#), !said(#"\b(?:will|is|are) (?:the )?(?:\w+ ){0,3}(?:roads?|streets?|river|creek) (?:going to |gonna )?flood\b"#) else { return nil }
        let alert = v.report.activeAlerts(at: v.now).first { $0.event.lowercased().contains("flood") }
        let p = span
        let isRising = alert != nil || v.spells(p.start.addingTimeInterval(-6 * 3600), p.end).contains { !$0.isFrozen && $0.isLikely && ($0.rainMM >= 20 || $0.kind == .storms) } || said(#"\b(?:high|swollen|rushing|raging|roaring|rising|fast|flooded|brown|muddy)\b"#)
        // A creek on a dry day is just a creek.
        guard isWater || isRising else { return nil }
        let isDriving = said(#"\b(?:driv\w*|truck|suv|car|jeep|van|motorcycle|road|street|underpass|highway|bridge|barricade|cones?|sign)\b"#) && !said(#"\b(?:walk\w*|play\w*|splash\w*|swim\w*|wad(?:e|ing)|kids?|dog|bike|biking)\b"#)
        return refuse("", isDriving ? "Turn around instead. \(v.units.distance == .miles ? "A foot" : "About 30 cm") of moving water can carry off most cars, and you can't tell how deep it is, or whether the road is still there, by looking"
                      : "\(v.units.distance == .miles ? "Six inches" : "About 15 cm") of fast water can knock an adult over, and floodwater hides drains, sharp debris, sewage, and live wires", isStream && !isWater ? "Creeks and rivers can rise fast after heavy rain, even once it stops" : nil, alert.map(alertLine))
    }

    private func thinIce() -> Reply? {
        // "We measured four inches out there. That'll hold my truck."
        let isMeasured = said(#"\b(?:\d+|one|two|three|four|five|six|seven|eight|ten|twelve) ?(?:inch(?:es)?|in)\b.*\bhold\b"#)
        guard isMeasured || said(#"\b(?:ponds?|lakes?|rivers?|creek|canal|reservoir|bay|marsh|pool|harbor)\b"#), isMeasured || said(#"\b(?:ice|frozen|froze|skinned over|skimmed over|skat(?:e|ing) on|freezes?|freezing|froze over|iced over|thin|thick|solid)\b"#),
              said(#"\b(?:walk\w*|skat\w*|play\w*|cross\w*|go|going|stand\w*|driv\w*|snow ?mobil\w*|sled\w*|fish\w*|safe|hold|thick\w*|enough|dog|kids?|out on|onto|on it|on the|hockey|ok|okay|solid|step|ride|atv)\b"#),
              !said(#"\b(?:river|lake|creek|canal|bay|pond|harbor) ?(?:side )?(?:path|trail|road|walk|drive|loop|front|house|side)\b"#),
              !said(#"\b(?:swim(?:ming)?|when will|will the|effect|snow|heated|boat)\b.*\b(?:lake effect|open|close)\b|\blake effect\b|\brink\b"#) else { return nil }
        return act("Don't trust it. A forecast can't tell you whether ice is thick enough to hold anyone, and it's never the same all the way across", "Stay off unless the people who look after that water have checked it and say it's open")
    }

    private func surf() -> Reply? {
        guard said(#"\brip ?(?:currents?|tides?)\b|\b(?:undertow|under ?tow|shore ?break|rogue waves?|sneaker waves?)\b|\b(?:red|double red|purple|black) flags?\b(?! warning)"#) || (said(#"\b(?:ocean|surf|waves|sea)\b"#) && said(#"\b(?:hurricane|tropical|rough|huge|big|high|no lifeguards?|closed|night|dark)\b"#) && said(#"\b(?:swim\w*|surf\w*|go in|get in|wad(?:e|ing)|body ?board\w*|boogie|dip|kids)\b"#)) else { return nil }
        return act("Stay out when red flags are up, when a lifeguard says so, or when there isn't one", "I can't see waves or rip currents, so check with the beach before you go", "If a current pulls you, float, call for help, and swim along the shore rather than back against it")
    }

    // MARK: Warnings

    /// What to do about a kind of alert.
    private func action(for event: String) -> String {
        let event = event.lowercased()
        if event.contains("tornado") { return "Go to a basement, or an inside room on the lowest floor, away from windows. Leave a mobile home for a sturdy building" }
        if event.contains("flood") { return "Stay off flooded roads and away from creeks, and move to higher ground if water rises" }
        if event.contains("thunderstorm") { return "Go inside, away from windows, until it passes" }
        if event.contains("heat") { return "Stay somewhere cool through the afternoon, drink water, and check on older neighbors" }
        if event.contains("cold") || event.contains("chill") { return "Stay in if you can, and cover all your skin if you can't" }
        if event.contains("snow squall") || event.contains("dust") { return "Stay off the roads until it passes" }
        if event.contains("winter") || event.contains("blizzard") || event.contains("ice storm") || event.contains("snow") { return "Put off driving if you can" }
        if event.contains("hurricane") || event.contains("tropical") || event.contains("surge") { return "Do what local officials say, and if they tell you to leave, go right away" }
        if event.contains("red flag") || event.contains("fire") { return "Don't burn anything outside" }
        if event.contains("wind") { return "Stay away from trees and power lines, and tie down anything loose" }
        return "Follow what local officials say"
    }

    /// "Can I ignore the flood warning?", "sirens are going off", "is the warning over?", "should we evacuate?"
    private func warning() -> Reply? {
        let active = v.report.activeAlerts(at: v.now)
        if said(#"\b(?:tornado|storm|warning|emergency)? ?sirens?\b"#), !said(#"\b(?:police|ambulance|fire ?truck|cop|test\w*|first (?:wednesday|saturday|tuesday))\b"#) {
            return act("Go inside now, to a basement or an inside room on the lowest floor, away from windows", active.first { $0.event.lowercased().contains("tornado") }.map(alertLine), "Stay there until the warning ends")
        }
        if said(#"\bevacuat\w*\b"#) {
            return act("If officials tell you to leave, go right away. Don't wait to see how bad it gets", active.first { $0.severity >= .severe }.map { alertLine($0) }, "Your local emergency office and 211 can tell you where to go")
        }
        let kind = AskQuestion.groups(#"\b(tornado|flash flood|flood|severe thunderstorm|thunderstorm|storm|heat|cold|wind chill|winter storm|winter|blizzard|ice storm|ice|snow squall|snow|hurricane|tropical storm|wind|fire|red flag|freeze|frost)(?: weather)? (warning|watch|advisory|alert)(?:s|es)?\b"#, q.raw)
            ?? AskQuestion.groups(#"\b()(warning|watch|advisory|alert)s?\b(?! (?:the|a|my|your|movies?|tv|it|him|her|them|for|out|over|on)\b)"#, q.raw)
        guard let kind else { return nil }
        let isPlain = q.isYesNo || q.raw.split(separator: " ").count <= 4 || said(#"^ (?:\w+ ){0,3}(?:what|when|how|which|where|why|is|are|any|does|will|did|tell|show|until)\b"#)
        let isSkipping = !isPlain && !active.isEmpty || said(#"\b(?:dramatic|hype\w*|over ?doing|overkill|cry(?:ing)? wolf|paranoid|a joke|for (?:tourists|wimps|babies|(?:some|any)(?:body|one) else|other people)|(?:does not|doesn't) (?:apply|matter|count)|not (?:for )?me|ignor\w*|skip\w*|blow(?:ing)? (?:it |that |this |the \w+ )?off|stay put|not (?:a )?big deal|no big deal|wait (?:it |this |that )?out|ride (?:it |this )?out|still (?:go|run|drive|play|walk|have|do|swim|hike|grill|work|mow)|anyway|even (?:though|with|if)|despite|bother\w*|over ?react\w*|over ?blown|exaggerat\w*|serious\w*|really|just (?:be )?(?:cautious|careful)|always (?:say|issue|send)|never (?:happens|hits)|false alarm|finish\w*|keep (?:\w+ing)|during)\b"#)
        let isOver = said(#"\b(?:over|expired?|lifted|cancel\w*|ended|done|finished|passed|gone|clear|all clear|still)\b"#) && !isSkipping
        let still = said(#"\bstill\b"#) && !said(#"\b(?:over|expired|lifted|gone)\b"#)
        if said(#"^ (?:(?:so|hey|ok|okay|and) )*(?:is|are|am) (?:we|i|there|it|\w+) (?:\w+ )?(?:under|in) (?:a|an|any|the)\b"#) { return nil }
        guard isSkipping || isOver || said(#"\b(?:what (?:should|do|does) (?:i|we)|take cover|shelter|go (?:to the )?basement|need to do)\b"#) else { return nil }
        let word = kind[1]
        if said(#"\b(?:what|how) (?:should|do|does|can|would) (?:i|we|you|a|the|it)\b|\bwhat (?:to do|if)\b"#), !word.isEmpty, !isSkipping {
            return act(action(for: word), active.first { $0.event.lowercased().contains(word) }.map(alertLine) ?? noAlert("\(word) \(kind[2])"))
        }
        let hits = word.isEmpty || word == "storm" ? active : active.filter { $0.event.lowercased().contains(word == "ice" ? "ice" : word) }
        guard let first = hits.max(by: { $0.severity < $1.severity }) else {
            // "Is it still on?" "No", and what else is: the rule for alerts says all of that.
            if still { return nil }
            let named = word.isEmpty ? "warning" : "\(word) \(kind[2])"
            // "Is the watch still on?" and "is it over?" want opposite words for the same thing.
            let isGone = isOver && q.isYesNo ? !still : nil
            let isKnown = v.report.knowsAlerts
            return Reply(text: "\(isKnown ? isGone.map { $0 ? "Yes. " : "No. " } ?? "" : "")\(noAlert(named)). If \(isOver && isKnown ? "another" : "one") goes out, act on it right away.\(isOver ? spells(in: ahead).first.map { " Looking ahead, \(tell($0).lowercasedFirst)." } ?? "" : "")", yes: isKnown ? isGone : nil, isChecked: true)
        }
        if isOver {
            return Reply(text: "\(q.isYesNo ? still ? "Yes. " : "No. " : "")\(Self.sentence(alertLine(first))) \(Self.sentence(action(for: first.event)))", yes: q.isYesNo ? still : nil, isChecked: true)
        }
        return Reply(text: "\(isSkipping ? "Don't ignore it. " : "")\(Self.sentence(alertLine(first))) \(Self.sentence(action(for: first.event)))", yes: nil, isChecked: true)
    }

    /// "There's no tornado warning for New York right now." But only when that's known.
    func noAlert(_ kind: String) -> String {
        switch v.report.alertCheck {
        case .failed(let last)?: "I couldn't check for warnings\(last.map { " since \(v.at($0))" } ?? ""), so look at weather.gov or local news"
        case .notCovered?: "I don't get weather warnings for \(place), so look at the national weather service there"
        case nil, .checked?: "There's no \(kind) for \(place) right now"
        }
    }

    // MARK: The last word

    /// Weather that hurts people, in a stretch of time.
    private struct Threat {
        var fact: String
        var advice: String
        /// Bad enough for anyone, rather than for someone fragile or working hard.
        var isForAnyone: Bool
    }

    private static let effort = #"(?:two a days|scrimmages?|yoga|crew|shift|moped|scooters?|e ?bikes?|doordash\w*|uber ?eats|courier|mascot|costumes?|band|bleachers|framing|tarping|haul\w*|\d+ ?milers?|trails?|carol\w*|photo ?shoot|wedding|ceremony|plunge|sledding|walk\w* (?:home|to|back|the|from|\d)|run|runs|running|runners?|jog\w*|work(?:ing|out|outs)?|work out|exercis\w*|training|practic\w*|hik\w*|bik(?:e|ing)|cycl\w*|ride|riding|mow\w*|garden\w*|rak(?:e|ing)|dig\w*|shovel\w*|roof\w*|construction|build(?:ing)? (?:a|the|my|our)|painting|play\w*|game|match|tournament|race|marathon|5k|10k|climb\w*|march\w*|movers|moving (?:day|truck|boxes|furniture|house|out|in|into)|landscap\w*|deliver\w*|football|soccer|tennis|baseball|softball|basketball|lacrosse|golf\w*|dance|dancing|recess|camp)"#
    private static let place = #"(?:outside|outdoors?|out(?! (?:of|what|how|if|when|why|where|for (?:a )?(?:cold|flu))\b)|yard|backyard|park|playground|beach|pool|lake|patio|deck|porch|balcony|stoop|roof|street|sidewalk|driveway|field|stands|stadium|parade|zoo|the fair|festival|concert|in line|bus stop|trail|woods|ball ?game|ball ?park|splash pad|campground|mail ?box|turned out|turn ?out|school|shed|stall|pen|hutch|barn|dog ?house|coop|kennel|pasture|stable|tent|camp\w*|(?:in|through|with) (?:the|this|that|all this|such) (?:\w+ )?(?:heat|cold|sun|snow|storm|rain|lightning|weather|wind|downpour)|through this)"#
    private static let posture = #"(?:go|going|be|being|stay\w*|sit\w*|sleep\w*|nap\w*|wait\w*|stand\w*|walk\w*|stroll\w*|eat\w*|tan|tanning|sunbath\w*|lay\w*|lie|lying|swim\w*|surf\w*|fish\w*|sail\w*|boat\w*|kayak\w*|paddle\w*|picnic|tailgat\w*|sled\w*|ski\w*|skat\w*|bring|take|taking|let|leave|leaving|left|keep|send\w*|drop\w*|live|hang\w*|party|grill\w*|cook\w*|trick or treat\w*)"#

    var isDriving: Bool { said(#"\b(?:driv\w*|road ?trips?|roads?|highway|commut\w*|car ride|make it (?:home|to|back|there)|get (?:home|to work|there|back)|head(?:ing)? (?:home|out|back|over)|uber|deliver\w*|motorcycle|hit the road|on the road|travel\w*|pick(?:ing)? (?:\w+ ){0,3}up|ship|haul\w*|tow\w*)\b"#) }
    private var isExposed: Bool {
        said(#"\b"# + Self.effort + #"\b"#) || (said(#"\b"# + Self.posture + #"\b"#) && said(#"\b"# + Self.place + #"\b"#)) || ((isFragile || isPet) && said(#"\b"# + Self.place + #"\b"#))
    }
    /// Only things: "can I leave my bike outside?", "is the rain going to hurt the grill?"
    private var isAboutThings: Bool {
        // "The baby's stroller lives on the porch, will it crack?"
        said(#"\b(?:bab(?:ys?|y's)|kids?'?|kid's|child's|dogs?|dog's|cat's|daughters?|daughter's|sons?|son's) (?:stroller|crib|toys?|bikes?|scooters?|swing|clothes|jacket|coat|bed|bowl|blankets?|shoes|boots|sled|pool toys)\b"#) && !said(#"\b(?:wear\w*|put on|under|over)\b"#) || !isFragile && !isPet && said(#"\b(?:hurt|ruin\w*|damag\w*|wreck\w*|goners?|toast|crack|explode|warp\w*|rust\w*) (?:it|them|the|my|our)\b|\b(?:is|are|will) (?:it|they|the \w+|my \w+) (?:be )?(?:ruined|toast|goners?|wrecked|damaged)\b"#)
            || !isFragile && !isPet && said(#"\b(?:leav(?:e|ing)|left|keep|store|put|cover|dry|hang|bring in)\b.*\b(?:beers?|sodas?|drinks|paint|guitar|records|instruments?|electronics|bikes?|cars?|trucks?|grill|furniture|cushions|packages?|laundry|clothes|towels?|plants?|flowers|tomatoes|tools|wood|umbrella|chairs?|tables?|boots|shoes|trash|recycling|decorations|lights|boat|mower|windows?|food|cooler|cake|groceries)\b"#)
    }

    /// Asks to be told it's all right, or says it's happening.
    private var asksPermission: Bool { q.asksLeave || asksDanger || q.isPlan || (isFragile || isPet) && (q.isYesNo || q.original.hasSuffix("?")) }

    /// "Is it dangerous?", "am I crazy to?" But "will I get soaked?" is only about the rain.
    private var asksDanger: Bool {
        said(#"\b(?:dangerous|risky|unsafe|bad idea|dumb|stupid|crazy|insane|mistake|regret|worr\w*|concerned|harm|hurt)\b"#) && !said(#"\b(?:ok|okay|safe|fine|alright|can i|can we|could i|no harm|any harm)\b"#)
    }

    /// "When" and "which day" have already picked the hours that work.
    private var asksForATime: Bool {
        // "Doordash tips are nuts when it snows" doesn't ask when.
        q.asksWhichDay || q.days.count >= 2 || (q.asksWhen && !said(#"\bwhen (?:it|its|the|there|we|i|you|they|he|she)\b"#))
            || said(#"\b(?:best|better|which|what|any|safest|coolest|nicest|good) (?:\w+ )?(?:days?|mornings?|afternoons?|evenings?|nights?|times?|hours?|weekends?)\b"#)
    }

    /// The last word on an answer. A rule that only knows about rain can't say yes to an afternoon that feels like 110°F.
    func checked(_ reply: Reply) -> Reply {
        // A yes about the sky is only about the sky.
        guard !reply.isChecked, !q.asksAboutWeather, !asksForATime else { return reply }
        // "Should we move it inside?" "Yes" is the warning.
        let isTurned = q.asksTrouble && !asksDanger
        if !asksDanger, reply.yes == isTurned { return reply }
        let sounds = reply.yes == true || AskQuestion.matches(#"(?i)^(?:yes|sure)\b|\blooks? (?:good|fine|dry|great|like the best)\b|\blook dry\b|\b(?:shouldn't be a problem|shouldn't get in the way|good weather|nothing unusual|now is good|stays light|would also work)\b"#, reply.text)
        let isReassuring = asksDanger || isTurned ? reply.yes == false : sounds
        let isClothes = q.has(Self.clothes) || said(#"\b(?:ponchos?|rain ?gear)\b"#)
        // A plan outside, or on the road, in weather that hurts.
        if isExposed || isDriving, !isAboutThings, !q.has(#"\b(air quality|aqi|pollen|flights?|fly|flying)\b"#), let threat = threat(reply.window ?? q.period ?? span) {
            let isKnown = mentions(threat, reply), isPlainPlan = !isTurned && !isClothes && !q.isChoice
            if isPlainPlan, asksPermission ? isReassuring || !isKnown : isReassuring && !q.isYesNo {
                let opening: String? = !q.isYesNo ? nil : asksDanger ? "Yes" : threat.isForAnyone ? "Better not" : "Only with care"
                return Reply(text: [opening, threat.fact, threat.advice].compactMap { $0 }.map(Self.sentence).joined(separator: " "), yes: q.isYesNo ? asksDanger : nil, isChecked: true)
            }
            // "Will the game stay dry?" gets its answer, and then a word about the heat.
            if !isKnown, threat.isForAnyone && (isReassuring || isClothes) || isReassuring && isClothes || isUnderdressed {
                var reply = reply
                reply.text += " " + ([reply.text.contains(threat.fact) ? nil : threat.fact, threat.advice] as [String?]).compactMap { $0 }.map(Self.sentence).joined(separator: " ")
                reply.isChecked = true
                return reply
            }
        }
        // A question about something that could hurt someone, answered by a rule that doesn't know about it: the facts, and no verdict.
        guard isReassuring || reply.yes != nil && !q.asksTrouble, isGrave else { return reply }
        return Reply(text: "I can only speak for the weather. \(factsOnly(reply.text))", yes: nil, isSpecific: reply.isSpecific, isChecked: true)
    }

    /// "Yes. Today looks good for camping: dry, 61 to 71°F." is "Today is dry, 61 to 71°F."
    func factsOnly(_ text: String) -> String {
        text.replacingOccurrences(of: Self.verdictWord, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\b(looks? good) for [^:.]+:"#, with: "is", options: .regularExpression)
            .replacingOccurrences(of: #"\blooks like the best day for [^:.]+:"#, with: "is", options: .regularExpression)
            .replacingOccurrences(of: "The weather shouldn't be a problem: ", with: "It's ").replacingOccurrences(of: "The weather shouldn't be a problem at ", with: "At ")
            .replacingOccurrences(of: "Good weather for open windows: ", with: "It's ")
    }

    /// Whether it's about something that belongs to a doctor, a firefighter, or an electrician, and not to a forecast.
    var isGrave: Bool { said(Self.grave) && !said(Self.harmless) }
    /// "Is it good weather for the fireworks show?" is only about the sky.
    private static let harmless = #"\b(?:fireworks (?:show|display)|see (?:the )?fireworks|watch (?:the )?fireworks|beer garden|wine tasting|smoke ?house|knee|joints?|arthritis|migraines?|sinus\w*|allerg(?:y|ies) (?:bad|season)|pollen)\b"#

    /// "Morning run in shorts and a hoodie", when it feels like zero.
    private var isUnderdressed: Bool {
        said(#"\b(?:no|without(?: an?| my| the)?|skip\w* (?:the|my)) (?:coat|jacket|gloves|mittens|hat|layers|boots)\b|\b(?:shorts|t ?shirt|tank top|strapless|bare (?:hands?|legs|arms)|barefoot|sneakers|hoodie|windbreaker|flip ?flops)\b"#)
    }

    /// A question no rule recognized can still be about going out in weather that hurts: "would a 6 week old be all right at the ballgame?"
    func unknownPlan() -> Reply? {
        guard isExposed || isDriving, asksPermission, !isAboutThings, !q.asksAboutWeather, !asksForATime, let threat = threat(q.period ?? span), threat.isForAnyone || isFragile || isPet else { return nil }
        let opening: String? = q.isChoice || !(q.isYesNo || q.original.contains("?")) || q.asksTrouble ? nil : threat.isForAnyone ? "Better not" : "Only with care"
        return Reply(text: [opening, threat.fact, threat.advice].compactMap { $0 }.map(Self.sentence).joined(separator: " "), yes: nil, isChecked: true)
    }

    private func mentions(_ threat: Threat, _ reply: Reply) -> Bool {
        AskQuestion.matches(#"(?i)\b(?:dangerous|frostbite|better (?:to|not)|don't|not (?:while|right now)|keep it short|go easy|heat exhaustion|(?:stay|go|get|keep them|bring them|be) (?:in|inside|out|off)|wait|skip|the next good time is)\b"#, reply.text)
    }

    /// Words that belong to an expert, not a forecast.
    private static let grave = "\\b(?:" + [
        // Bodies.
        #"medic\w*|meds?|pills?|insulin|inhalers?|epi ?pens?|epinephrine|oxygen|cpap|dialysis|chemo\w*|doses?|overdos\w*|nitro\w*|aspirin|ibuprofen|prescriptions?|stents?|pacemaker|surgery|stitches|concussion|contractions|water broke|in labor"#,
        #"hospital|ambulance|911|emergency|urgent care|er|doctor says|cardiologist|poison\w*|pains?|painful|hurts|hurting|swell\w*|swollen|puff(?:y|ing)|hives|rash|blister\w*|bleed\w*|blood|fever|infect\w*|numb\w*|tingl\w*|vomit\w*|threw up|throwing up|nause\w*"#,
        #"frost ?bit\w*|hypothermi\w*|heat ?strokes?|seizures?|faint\w*|dizz\w*|confused|unconscious|passed out|chest|breath\w*|wheez\w*|chok\w*|allergic|stung|sting|bitten|snake|drunk|tipsy|stoned"#,
        // Fire, fumes, and power.
        #"carbon ?monoxide|co alarms?|gas leak|propane|kerosene|gasoline|lighter fluid|generators?|heaters?|furnace vent|chimney|blow ?torch\w*|electrocut\w*|outlets?|breakers?|fuse ?box|extension cords?|power strips?|wiring|power lines?|wires?|candles?|flares?|fireworks|firecrackers?|explosives?|hot ashes|embers"#,
        // Water, height, and everything else.
        #"flood ?waters?|drown\w*|life ?(?:jackets?|vests?)|helmets?|seat ?belts?|car ?seats?|unsupervised|unattended|by (?:him|her|them)sel(?:f|ves)|undertow|rip currents?|thin ice|chain ?saws?|scaffold\w*|harness|avalanches?|wildfires?|evacuat\w*|shelter in place|barricades?|guns?|trench"#
    ].joined(separator: "|") + ")\\b"

    private var isStayingOut: Bool { said(#"\b(?:stay\w*|leav\w*|left|sleep\w*|keep|live|lives|overnight|all (?:day|night)|turned out|kennel|dog ?house|coop|shed)\b"#) }

    private func threat(_ asked: AskPeriod) -> Threat? {
        // With nothing left of the hours asked about, the next few are what matters.
        let p = v.hours(asked.start, asked.end).isEmpty && asked.end <= v.now.addingTimeInterval(3600) ? AskPeriod(shape: .hours, start: v.now, end: v.now.addingTimeInterval(3 * 3600), name: "in the next few hours") : asked
        var hours = v.hours(p.start, p.end)
        // A day out is in the daytime. Nobody takes the kids to the park at midnight.
        if p.shape == .day || p.shape == .days, !isStayingOut { hours = hours.filter { (7..<21).contains(v.hour($0.time)) } + hours.filter { !(7..<21).contains(v.hour($0.time)) && hours.count < 4 } }
        let alerts = v.report.activeAlerts(at: v.now).filter { ($0.endTime ?? .distantFuture) > p.start && ($0.startTime ?? .distantPast) < p.end }
        func alert(_ words: String...) -> WeatherAlert? { alerts.filter { hit in words.contains { hit.event.lowercased().contains($0) } && hit.event.lowercased().contains("warning") }.max { $0.severity < $1.severity } }
        if let worst = alert("tornado", "hurricane", "extreme wind", "tsunami", "storm surge") { return Threat(fact: alertLine(worst), advice: action(for: worst.event), isForAnyone: true) }
        let isNow = p.start <= v.now.addingTimeInterval(1800)
        if isDriving {
            if let flood = alert("flood") { return Threat(fact: alertLine(flood), advice: "If you can wait it out, do. Turn around at any water on the road, because you can't tell how deep it is", isForAnyone: true) }
            if let road = alert("blizzard", "ice storm", "snow squall", "dust"), let trouble = roadTrouble(p)?.text ?? Optional(alertLine(road)) { return Threat(fact: trouble, advice: "Better to wait if you can", isForAnyone: true) }
            var later = p; later.end = max(p.end, p.start).addingTimeInterval(p.shape == .hour || p.shape == .now ? 2 * 3600 : 0)
            if let trouble = roadTrouble(p) ?? roadTrouble(later), trouble.isBad { return Threat(fact: trouble.text, advice: trouble.clears.map { "It's easier after \(v.at($0))" } ?? "Wait if you can", isForAnyone: true) }
            if !isExposed { return nil }
        }
        let storms = spells(in: p).first { $0.kind == .storms && $0.isLikely }
        if let storms, isNow, underway?.kind == .storms || p.shape == .now || p.shape == .hour { return Threat(fact: v.says(shown(storms, p), chance: storms.chance), advice: "If you can hear thunder, lightning can reach you. Stay inside until 30 minutes after the last of it", isForAnyone: true) }
        if let severe = alert("thunderstorm") { return Threat(fact: alertLine(severe), advice: action(for: severe.event), isForAnyone: true) }
        func feels(_ hour: HourlyForecast) -> Double { f(hour.apparentTemperature ?? hour.temperature) }
        let isHard = said(#"\b"# + Self.effort + #"\b"#), isWeak = isFragile || isPet
        if let hottest = hours.max(by: { feels($0) < feels($1) }), feels(hottest) >= (isWeak ? 90 : isHard ? 95 : 100) || (alert("heat") != nil && feels(hottest) >= 90) {
            let isGrave = feels(hottest) >= 103 || (isWeak && feels(hottest) >= 98) || alert("heat") != nil
            let feel = "It feels like \(v.temp(hottest.apparentTemperature ?? hottest.temperature)) \(p.shape == .hour ? p.phrase : "around \(v.at(hottest.time))")\(feels(hottest) >= 103 ? ", which is dangerous" : "")"
            let isAnimal = isPet && !isFragile
            return Threat(fact: feel, advice: isAnimal ? "Keep them inside where it's cool, with water. Hot pavement burns paws, too" : isWeak ? "Heat is harder on \(isChild && !isElder ? "children" : "some people"), so \(isGrave ? "keep them somewhere cool, with water, and go out early or late" : "keep it short, with shade and plenty of water")" : "If you have to be out, keep it short, drink water, and rest somewhere cool. Early morning is safer", isForAnyone: isGrave)
        }
        // Over a whole day, the cold that counts is the middle of it, when people go out.
        let middle = p.shape == .day && !isStayingOut ? hours.filter { (10..<18).contains(v.hour($0.time)) } : hours
        if let coldest = (middle.isEmpty ? hours : middle).min(by: { feels($0) < feels($1) }), feels(coldest) <= (isPet ? isStayingOut ? 32 : 20 : isWeak ? 15 : 0) {
            let isGrave = feels(coldest) <= -10 || (isWeak && feels(coldest) <= 0) || (isPet && isStayingOut && feels(coldest) <= 20)
            let feel = "It feels like \(v.temp(coldest.apparentTemperature ?? coldest.temperature)) \(p.shape == .hour ? p.phrase : "around \(v.at(coldest.time))")\(feels(coldest) <= -10 ? ", cold enough for frostbite" : "")"
            return Threat(fact: feel, advice: isPet && !isFragile ? said(#"\b"# + Self.livestock + #"\b"#) ? "They need a dry place out of the wind, extra hay, and water that hasn't frozen. Bring in any that are young, old, or sick" : "Pets shouldn't stay out for long below freezing, so bring them in" : isWeak ? "Cold is harder on \(isChild && !isElder ? "children" : "some people"), so keep it to a few minutes, with a hat, mittens, and layers" : "Cover all your skin, keep it short, and come in at the first numbness", isForAnyone: isGrave)
        }
        if isExposed, let ice = spells(in: p).first(where: { $0.isLikely && ($0.kind == .ice || $0.snowCM >= 10) }) {
            return Threat(fact: v.says(shown(ice, p), chance: ice.chance), advice: ice.start > v.now ? "Be home before it starts" : "Stay in until it's over, unless you have to go", isForAnyone: true)
        }
        if let storms, storms.start < p.end { return Threat(fact: v.says(shown(storms, p), chance: storms.chance), advice: "Be inside before it starts, and stay in until 30 minutes after the last thunder", isForAnyone: true) }
        if let wind = v.wind(p.start, p.end), wind.gust >= 93 { return Threat(fact: "Gusts reach \(v.speed(wind.gust)), strong enough to bring down trees and lines", advice: "Stay inside until it eases", isForAnyone: true) }
        return nil
    }
}
