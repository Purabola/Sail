import Foundation

/// One SAT Reading & Writing style multiple-choice question: a short passage, a question, four
/// choices. All passages, people and works named here are invented for Sail.
struct ReadingQuestion: Hashable {
    enum Kind: String, CaseIterable {
        case wordsInContext = "Words in Context"
        case transitions = "Transitions"
        case boundaries = "Boundaries"
        case formStructureSense = "Form, Structure, and Sense"
        case centralIdeas = "Central Ideas"
        case commandOfEvidence = "Command of Evidence"
        case inferences = "Inferences"
        case rhetoricalSynthesis = "Rhetorical Synthesis"
    }

    let kind: Kind
    let passage: String
    let question: String
    let choices: [String]
    let correctIndex: Int
    let explanation: String

    var correctChoice: String { choices[correctIndex] }

    /// The same question with its choices in a new order, the answer still tracked.
    func shuffled(using rng: inout some RandomNumberGenerator) -> ReadingQuestion {
        let order = choices.indices.shuffled(using: &rng)
        return ReadingQuestion(kind: kind, passage: passage, question: question,
                               choices: order.map { choices[$0] },
                               correctIndex: order.firstIndex(of: correctIndex)!, explanation: explanation)
    }
}

enum ReadingBank {
    static func question(using rng: inout some RandomNumberGenerator) -> ReadingQuestion {
        all.randomElement(using: &rng)!.shuffled(using: &rng)
    }

    static func question(kind: ReadingQuestion.Kind, using rng: inout some RandomNumberGenerator) -> ReadingQuestion {
        all.filter { $0.kind == kind }.randomElement(using: &rng)!.shuffled(using: &rng)
    }

    /// Written with the right answer first (easy to proofread), then given a fixed shuffle so the
    /// stored order isn't always A. Draws shuffle again.
    static let all: [ReadingQuestion] = {
        var rng = SeededGenerator(seed: 0x5A11_2EAD)
        return source.map { $0.shuffled(using: &rng) }
    }()

    private static let wordsQuestion = "Which choice completes the text with the most logical and precise word or phrase?"
    private static let transitionQuestion = "Which choice completes the text with the most logical transition?"
    private static let conventionsQuestion = "Which choice completes the text so that it conforms to the conventions of Standard English?"
    private static let mainIdeaQuestion = "Which choice best states the main idea of the text?"
    private static let completeQuestion = "Which choice most logically completes the text?"
    private static let notesIntro = "While researching a topic, a student has taken the following notes:\n"

    private static func q(_ kind: ReadingQuestion.Kind, _ passage: String, _ question: String,
                          right: String, wrong: [String], _ why: String) -> ReadingQuestion {
        ReadingQuestion(kind: kind, passage: passage, question: question, choices: [right] + wrong, correctIndex: 0, explanation: why)
    }

    private static let source: [ReadingQuestion] = [
        // MARK: Words in Context
        q(.wordsInContext,
          "Marine biologist Ana Ferreira expected the coral fragments she transplanted to the damaged reef to struggle, since the water there was warmer than in the nursery where they had grown. Instead, the fragments proved remarkably ______: within a year, most had not only survived but had begun to spawn.",
          wordsQuestion, right: "resilient", wrong: ["conspicuous", "dormant", "uniform"],
          "The fragments thrived despite harsh conditions, which is what \"resilient\" means; \"dormant\" contradicts their spawning."),
        q(.wordsInContext,
          "Critics often describe the novelist's prose as ______, and the label fits: her sentences rarely run longer than a dozen words, she avoids adjectives almost entirely, and whole chapters pass without a single metaphor.",
          wordsQuestion, right: "spare", wrong: ["ornate", "erratic", "derivative"],
          "Short sentences with few adjectives and no metaphors describe plain, \"spare\" prose; \"ornate\" is the opposite."),
        q(.wordsInContext,
          "The committee was careful not to overstate its conclusions. Although the data suggested that the new bus routes had shortened commutes, the authors noted that the study covered only three months and called its findings provisional, a qualification that several city officials ignored when they later cited the report as proof.",
          "As used in the text, what does the word \"qualification\" most nearly mean?",
          right: "limiting statement", wrong: ["required credential", "entry requirement", "special skill"],
          "Calling the findings provisional limits the claim, so the \"qualification\" is a statement that restricts it."),
        q(.wordsInContext,
          "Historians once assumed that medieval farmers rarely traveled beyond their own villages. Recent analyses of court records ______ that view, revealing that many peasants regularly journeyed to distant markets and even appeared as witnesses in towns several days' walk from home.",
          wordsQuestion, right: "complicate", wrong: ["corroborate", "anticipate", "popularize"],
          "Evidence that farmers did travel challenges the old assumption, so the records \"complicate\" it rather than \"corroborate\" (confirm) it."),
        q(.wordsInContext,
          "When the drought began, the young oak trees in the study plots did not die, but their growth was arrested: for three summers they added almost no height or girth, resuming their normal pace only after the rains returned.",
          "As used in the text, what does the word \"arrested\" most nearly mean?",
          right: "halted", wrong: ["captured", "attracted", "punished"],
          "The trees added almost no growth until the rain came back, so their growth was stopped, or \"halted.\""),
        q(.wordsInContext,
          "Despite the composer's reputation for ______, her letters reveal a woman who agonized over every measure, sometimes revising a single phrase dozens of times before allowing it to be performed.",
          wordsQuestion, right: "spontaneity", wrong: ["meticulousness", "obscurity", "solemnity"],
          "\"Despite\" signals a contrast with her slow, careful revising, so her reputation must be for \"spontaneity\"; \"meticulousness\" would agree with the letters, not contrast with them."),

        // MARK: Transitions
        q(.transitions,
          "Early telescopes produced images with colored fringes because their glass lenses bent different colors of light by slightly different amounts. Curved mirrors do not have this flaw, since they reflect all colors at the same angle. ______ many eighteenth-century astronomers turned to reflecting telescopes, which gathered light with mirrors instead of lenses.",
          transitionQuestion, right: "Consequently,", wrong: ["Nevertheless,", "In contrast,", "For instance,"],
          "Turning to mirror telescopes is a result of the mirrors' advantage, so \"Consequently\" fits."),
        q(.transitions,
          "Most plants survive drought by conserving as much water as they can, closing the pores on their leaves to limit evaporation. The resurrection fern takes the opposite approach. ______ it allows itself to dry out almost completely, curling into a brittle brown mass that can revive within a day of rainfall.",
          transitionQuestion, right: "Instead,", wrong: ["Likewise,", "For this reason,", "Moreover,"],
          "The fern does the opposite of conserving water, so the sentence describes what it does \"Instead.\""),
        q(.transitions,
          "City planners expected the new bike-share program to be used mostly by commuters during the morning and evening rush hours. Ride data from the program's first year, ______ showed that the busiest period was Saturday afternoon, when riders took long, leisurely trips through the parks.",
          transitionQuestion, right: "however,", wrong: ["for example,", "similarly,", "in other words,"],
          "The data contradicted the planners' expectation, so a contrasting transition, \"however,\" is needed."),
        q(.transitions,
          "The painter Rosa Lindqvist rarely worked from life. She preferred to paint landscapes from memory, often years after visiting a place. ______ her best-known painting, a fjord at dawn, was completed in a city apartment more than a decade after her only trip to Norway.",
          transitionQuestion, right: "For example,", wrong: ["However,", "Instead,", "Even so,"],
          "The fjord painting is an instance of her painting from memory, so \"For example\" introduces it."),
        q(.transitions,
          "Ostriches cannot fly: their wings are far too small to lift their heavy bodies. ______ the wings are hardly useless. Ostriches spread them for balance while sprinting, use them to shade their chicks, and wave them in displays during courtship.",
          transitionQuestion, right: "Still,", wrong: ["Thus,", "Similarly,", "Specifically,"],
          "The wings can't be used to fly yet have other uses, a contrast that \"Still\" signals."),

        // MARK: Boundaries
        q(.boundaries,
          "Launched in 1977, the twin Voyager spacecraft have now traveled so far from Earth that their radio ______ moving at the speed of light, need many hours to reach the antennas that listen for them.",
          conventionsQuestion, right: "signals,", wrong: ["signals", "signals;", "signals:"],
          "\"Moving at the speed of light\" is an interrupting phrase, so it needs a comma on each side to match the one after \"light.\""),
        q(.boundaries,
          "The museum's oldest map was drawn on sheepskin rather than ______ that choice of material may explain why the map has survived nearly seven centuries of handling with only minor damage.",
          conventionsQuestion, right: "paper;", wrong: ["paper,", "paper", "paper, being"],
          "Both sides are complete sentences, so a semicolon is needed; a comma alone creates a comma splice, and no punctuation creates a run-on."),
        q(.boundaries,
          "The judges praised the winning project for one quality above ______ its clarity. The student had explained a complicated idea about soil chemistry so plainly that even the youngest visitors could follow it.",
          conventionsQuestion, right: "all:", wrong: ["all;", "all, which", "all"],
          "A colon can introduce the single quality being named; a semicolon would need a full sentence after it."),
        q(.boundaries,
          "Entomologist Mara Kell has observed that the honeybees ______ return to the hive carrying pollen from a single plant species dance slightly differently from bees that bring back mixed pollen.",
          conventionsQuestion, right: "that", wrong: ["that,", ", that", ", which"],
          "\"That return to the hive…\" identifies which bees, so it is essential and takes no commas; the subject \"honeybees\" must stay attached to the verb \"dance.\""),
        q(.boundaries,
          "Each spring, the town's two ______ the Riverside Market and the Hilltop Farm Stand, compete to sell the season's first strawberries, and the winner hangs a hand-painted sign announcing the date.",
          conventionsQuestion, right: "markets,", wrong: ["markets", "market's,", "markets—"],
          "The names rename \"markets,\" so the appositive needs commas on both sides to match the comma after \"Stand\"; \"market's\" is a possessive, not a plural."),

        // MARK: Form, Structure, and Sense
        q(.formStructureSense,
          "The collection of letters, photographs, and travel diaries that the explorer left to the university ______ now housed in a climate-controlled room, where scholars may view it by appointment.",
          conventionsQuestion, right: "is", wrong: ["are", "were", "have been"],
          "The subject is the singular \"collection\" (as \"it\" confirms), and \"now\" calls for the present tense: \"is.\""),
        q(.formStructureSense,
          "When the archaeologists finally opened the sealed chamber beneath the temple, they discovered that its painted walls ______ almost perfectly preserved for more than three thousand years, their colors still vivid in the lamplight.",
          conventionsQuestion, right: "had remained", wrong: ["remain", "will remain", "are remaining"],
          "The preserving happened before the past-tense discovery, so the past perfect \"had remained\" is needed."),
        q(.formStructureSense,
          "Hoping to reduce food waste, the school cafeteria began weighing the scraps left on trays at the end of each lunch period. Within a month, the cafeteria had used those numbers to redesign ______ menu, dropping the three dishes that students most often threw away.",
          conventionsQuestion, right: "its", wrong: ["their", "it's", "they're"],
          "The pronoun refers to the singular \"cafeteria\" and shows possession, so \"its\" (not the contraction \"it's\") is correct."),
        q(.formStructureSense,
          "Along the bottom of the canyon ______ a narrow stream and a line of cottonwood trees, the only green in a landscape of bare red rock that stretches for miles in every direction.",
          conventionsQuestion, right: "run", wrong: ["runs", "has run", "is running"],
          "The subject comes after the verb and is plural (\"a stream and a line of trees\"), so the plural \"run\" agrees with it."),
        q(.formStructureSense,
          "Having spent two years cataloging every lizard on a small volcanic island off the coast of Chile, ______ a species she had never recorded, hiding in a crevice near the summit on the last morning of her fieldwork.",
          conventionsQuestion, right: "the biologist was astonished to find",
          wrong: ["astonishment came to the biologist on finding", "the island astonished the biologist by revealing", "the biologist's astonishment came from finding"],
          "The person who spent two years cataloging must come right after the opening phrase, so the subject must be \"the biologist.\""),
        q(.formStructureSense,
          "To protect the fragile alpine meadows, the park's new guidelines ask hikers to stay on marked trails, to carry out all of their trash, and ______ campfires to the metal rings at designated campsites.",
          conventionsQuestion, right: "to limit", wrong: ["limiting", "they limit", "limited"],
          "The list is built of parallel \"to\" phrases (\"to stay,\" \"to carry\"), so the last item must be \"to limit.\""),

        // MARK: Central Ideas
        q(.centralIdeas,
          "For decades, city planners measured a street's success by how many cars it could move. Transportation researcher Ines Mora argues that this measure leaves out most of what a street does. A street, she points out, is also where people shop, meet neighbors, and let children play, and a design that speeds up traffic can make all of those activities harder. Planners, she concludes, should judge streets by everything that happens on them.",
          mainIdeaQuestion, right: "Mora argues that streets should be judged by more than how efficiently they carry cars.",
          wrong: ["Mora claims that cars should be banned from most city streets.",
                  "Mora explains that planners have recently begun designing streets for children.",
                  "Mora shows that faster traffic encourages people to shop on city streets."],
          "Mora's point is that car traffic is only one of many things a street is for; she never calls for a ban."),
        q(.centralIdeas,
          "Every evening, old Tomasz walked to the end of the pier and back, though the doctor had told him the cold air did his lungs no good. His daughter scolded him; his neighbors shook their heads. But from the end of the pier he could see the lighthouse where he had worked for forty years, and watching its beam sweep the water, he felt, for a few minutes, that his days still had a shape.",
          mainIdeaQuestion, right: "Tomasz's walk gives him a sense of continuity and purpose that matters more to him than the risk to his health.",
          wrong: ["Tomasz walks the pier mainly because he wants to prove his doctor wrong.",
                  "Tomasz regrets the many years he spent working at the lighthouse.",
                  "Tomasz's neighbors admire his determination to stay active."],
          "The walk lets him reconnect with his life's work and feel his days \"still had a shape,\" despite the doctor's warning."),
        q(.centralIdeas,
          "Many people picture glaciers as frozen and still, but glacial ice is always moving. Under its own enormous weight, the ice slowly deforms, flowing like extremely thick syrup, and the whole mass can also slide over a thin layer of meltwater at its base. As a result, a glacier can carry boulders for many kilometers, grinding the rock beneath it and carving valleys with a distinctive U shape.",
          mainIdeaQuestion, right: "Glaciers are constantly moving, and that movement reshapes the land beneath them.",
          wrong: ["Glaciers are melting faster than most people realize.",
                  "Meltwater, not ice, is what carves U-shaped valleys.",
                  "Glacial ice is softer than rock, so glaciers are easily worn away by the ground beneath them."],
          "The text corrects the idea that glaciers are still and explains how their motion carries rock and carves valleys."),
        q(.centralIdeas,
          "When ecologist Priya Nandakumar placed small recorders in a patch of restored prairie, she expected to use them only for counting birds. But the recordings also captured insects, frogs, wind, and even the rumble of distant tractors. Nandakumar now argues that such \"soundscapes\" can serve as a quick overall check on an ecosystem's health, since a richer mix of animal sounds tends to signal a richer mix of species.",
          mainIdeaQuestion, right: "Nandakumar suggests that recordings of all the sounds in a habitat can help researchers judge the habitat's health.",
          wrong: ["Nandakumar found that tractor noise drives animals away from restored prairies.",
                  "Nandakumar's recorders could not capture bird songs clearly.",
                  "Nandakumar argues that counting birds is the most reliable way to judge an ecosystem."],
          "Her conclusion is that a whole soundscape, not just birdsong, offers a quick measure of ecosystem health."),
        q(.centralIdeas,
          "Many American public libraries grew out of older subscription libraries, in which members paid a yearly fee to share a collection of books that none of them could afford alone. Over time, as more people came to believe that reading benefited an entire community, towns began funding libraries through taxes and opening them to all residents rather than only to paying members.",
          mainIdeaQuestion, right: "Many public libraries developed from fee-based libraries as the belief that reading serves the whole community spread.",
          wrong: ["Subscription libraries had larger collections than today's public libraries.",
                  "Most towns raised taxes to build schools rather than libraries.",
                  "Most residents refused to pay taxes to support libraries."],
          "The text traces how members-only libraries became tax-funded public ones as views about reading changed."),

        // MARK: Command of Evidence
        q(.commandOfEvidence,
          "Biologist Leo Achterberg hypothesizes that blackbirds living in cities sing at a higher pitch than blackbirds living in forests because low-pitched notes are drowned out by the low rumble of traffic.",
          "Which finding, if true, would most directly support Achterberg's hypothesis?",
          right: "Blackbirds in a city park sang at a higher pitch on busy weekdays than on quiet holidays when traffic was light.",
          wrong: ["Forest blackbirds sang more often in the early morning than in the afternoon.",
                  "City blackbirds and forest blackbirds ate similar kinds of insects.",
                  "A few forest blackbirds sang at a higher pitch than some city blackbirds."],
          "Pitch rising and falling with traffic in the same place ties the higher pitch directly to traffic noise."),
        q(.commandOfEvidence,
          "Some historians argue that a sharp rise in the price of salt in the region during the 1620s was caused by a drought that reduced production at the region's coastal salt pans.",
          "Which finding, if true, would most directly weaken this argument?",
          right: "Records from the salt pans show that production during the 1620s was as high as in any earlier decade.",
          wrong: ["Salt was used to preserve fish and meat throughout the region.",
                  "The price of grain also rose during several years of the 1620s.",
                  "Letters written in the 1620s often complain about the cost of salt."],
          "If production never fell, a drought could not have raised prices by cutting production."),
        q(.commandOfEvidence,
          "In the poem \"Low Tide,\" the speaker walks along a harbor beach in the evening and reflects on how the retreating water exposes things that the sea usually keeps hidden from view.",
          "Which quotation from \"Low Tide\" most effectively illustrates the claim that the retreating water exposes what is usually hidden?",
          right: "\"The water draws its curtain back and shows / the crabs, the broken plates, the anchor chain\"",
          wrong: ["\"The gulls are loud above the harbor wall\"",
                  "\"I walk here every evening after work\"",
                  "\"By morning, the tide will come in again\""],
          "Only this line shows the water pulling back to reveal objects that are normally underwater."),
        q(.commandOfEvidence,
          "A student surveyed 120 classmates about sleep. Those who reported using a phone in bed averaged 6.4 hours of sleep on school nights, while those who did not averaged 7.3 hours. The student concludes that using a phone in bed may reduce sleep but admits that the survey cannot prove this.",
          "Which finding, if true, would most strongly suggest that something other than phone use explains the difference in sleep?",
          right: "Students who used phones in bed were also far more likely to have after-school jobs that ended late in the evening.",
          wrong: ["Some students who did not use phones in bed still slept fewer than seven hours.",
                  "Students who used phones in bed said they enjoyed the apps they used.",
                  "The average amount of sleep among all 120 students was about seven hours."],
          "Late jobs are a different cause that could shorten sleep for the same group of students."),
        q(.commandOfEvidence,
          "In a novel about three generations of a family in Ohio, the narrator describes her grandfather, Emil, as a man who could never resist taking an object apart to find out how it worked.",
          "Which quotation from the novel most effectively illustrates this claim?",
          right: "\"By the time I arrived, he had already unscrewed the back of the new radio and laid its parts in neat rows across the kitchen table.\"",
          wrong: ["\"He liked his coffee strong and drank it standing by the window.\"",
                  "\"Every Sunday he wore the same gray coat to church, no matter the weather.\"",
                  "\"He told me once that he had wanted to be a pilot when he was young.\""],
          "Only the radio scene shows Emil taking something apart, and immediately, as the claim describes."),

        // MARK: Inferences
        q(.inferences,
          "Bakers have long noticed that bread made with a sourdough starter stays fresh longer than bread made with commercial yeast alone. Sourdough starters contain bacteria that produce acids, and these acids slow the growth of mold. A bakery that switches its loaves from commercial yeast to a sourdough starter should therefore expect ______",
          completeQuestion, right: "its bread to grow mold more slowly than before.",
          wrong: ["its bread to rise more quickly than before.",
                  "to need fewer bacteria in its kitchen.",
                  "its customers to prefer the taste of yeast bread."],
          "The starter's acids slow mold, so the new loaves should mold more slowly."),
        q(.inferences,
          "In a study of a lake's food web, researchers removed a species of small fish that feeds on water fleas. Water fleas, in turn, feed on algae. After the fish were removed, the water flea population grew rapidly. Based on these relationships, the researchers predicted that ______",
          completeQuestion, right: "the amount of algae in the lake would decrease.",
          wrong: ["the water fleas would begin eating the remaining fish.",
                  "the amount of algae in the lake would increase.",
                  "every other fish species would disappear from the lake."],
          "More water fleas means more algae eaten, so the algae should decline."),
        q(.inferences,
          "Archaeologists excavating a 2,000-year-old coastal settlement found thousands of fish bones but almost no fishhooks or net weights. They did find the remains of low stone walls built across a shallow tidal channel. Because fish swimming in at high tide would have been trapped behind such walls as the water drained away, the archaeologists concluded that the residents most likely ______",
          completeQuestion, right: "caught fish by trapping them rather than with hooks or nets.",
          wrong: ["obtained most of their fish by trading with distant communities.",
                  "built the walls to protect their homes from flooding.",
                  "rarely ate fish except during festivals."],
          "Many fish bones, almost no hooks or nets, and walls that trap fish all point to trapping."),
        q(.inferences,
          "The violinist Mira Saito practices new pieces at an extremely slow tempo, playing each passage so slowly that it hardly sounds like music. She says that slow practice lets her notice tiny errors in finger placement that would be hidden at full speed. If Saito is correct, a student who practices only at full tempo is likely to ______",
          completeQuestion, right: "repeat small errors without realizing it.",
          wrong: ["lose interest in practicing difficult pieces.",
                  "play with more emotion than Saito does.",
                  "notice errors more quickly than a student who practices slowly."],
          "If full speed hides small errors, a full-speed-only student won't notice, and so will keep making them."),
        q(.inferences,
          "A city replaced the lawn in one of its parks with native wildflowers and shrubs. The following summer, volunteers counted twice as many bees in that park as in a nearby park that still had only grass. However, the volunteers then learned that a beekeeper had placed several hives beside the wildflower park that same spring. As a result, the volunteers cannot be sure that ______",
          completeQuestion, right: "the new plantings were responsible for the higher number of bees.",
          wrong: ["the park with only grass had any bees at all.",
                  "wildflowers are more attractive to people than grass is.",
                  "the beekeeper's hives contained honeybees."],
          "The nearby hives offer another explanation for the extra bees, so the plantings may not be the cause."),

        // MARK: Rhetorical Synthesis
        q(.rhetoricalSynthesis,
          notesIntro + "• The axolotl is a salamander native to lakes near Mexico City.\n• Unlike most salamanders, it usually keeps its gills and lives in water its whole life.\n• It can regrow lost limbs and even parts of its heart and spinal cord.\n• Scientists study axolotls to learn how regeneration might someday be encouraged in human tissue.",
          "The student wants to explain why scientists are interested in axolotls. Which choice most effectively uses relevant information from the notes to accomplish this goal?",
          right: "Because axolotls can regrow limbs and even parts of the heart and spinal cord, scientists study them to learn how human tissue might someday regenerate.",
          wrong: ["Axolotls are salamanders native to lakes near Mexico City.",
                  "Unlike most salamanders, axolotls usually keep their gills and live in water their entire lives.",
                  "Axolotls, which live near Mexico City, are a kind of salamander that stays in the water."],
          "Only this choice gives the reason for scientists' interest: the axolotl's power to regenerate."),
        q(.rhetoricalSynthesis,
          notesIntro + "• A suspension bridge hangs its deck from cables draped over tall towers.\n• A beam bridge rests its deck directly on supports placed beneath it.\n• Suspension bridges can span more than a kilometer between towers.\n• Beam bridges are simpler and cheaper to build but are usually limited to short spans.",
          "The student wants to emphasize a difference between the two kinds of bridges. Which choice most effectively uses relevant information from the notes to accomplish this goal?",
          right: "While beam bridges are simpler and cheaper to build, suspension bridges can stretch much farther, spanning more than a kilometer between towers.",
          wrong: ["Suspension bridges hang their decks from cables draped over tall towers.",
                  "Both suspension bridges and beam bridges carry a deck over an obstacle.",
                  "Beam bridges rest their decks on supports beneath them, and they are simple to build."],
          "This choice contrasts the two types directly; the others describe only one type or a similarity."),
        q(.rhetoricalSynthesis,
          notesIntro + "• Lena Hart was a composer and sound designer.\n• For her piece Harbor, she recorded foghorns, ship engines, and gulls at a working port.\n• She arranged the recordings into a twelve-minute composition with no traditional instruments.\n• Critics called Harbor \"a portrait of the port drawn entirely in sound.\"",
          "The student wants to describe Harbor to an audience unfamiliar with Lena Hart. Which choice most effectively uses relevant information from the notes to accomplish this goal?",
          right: "Composer and sound designer Lena Hart built Harbor, a twelve-minute piece with no traditional instruments, entirely from recordings of a working port's foghorns, ship engines, and gulls.",
          wrong: ["Critics called Harbor \"a portrait of the port drawn entirely in sound.\"",
                  "Hart, who recorded foghorns, was a composer.",
                  "Harbor is a twelve-minute composition."],
          "Only this choice introduces Hart and explains what Harbor is made of."),
        q(.rhetoricalSynthesis,
          notesIntro + "• Mount Everest's summit is about 8,849 meters above sea level, the highest on Earth.\n• Mauna Kea, a volcano in Hawaii, rises about 4,207 meters above sea level.\n• Much of Mauna Kea lies underwater; measured from its base on the ocean floor, it is about 10,200 meters tall.\n• Measured from base to summit, Mauna Kea is taller than Everest.",
          "The student wants to explain how Mauna Kea can be described as taller than Everest. Which choice most effectively uses relevant information from the notes to accomplish this goal?",
          right: "Although Mauna Kea's summit is only about 4,207 meters above sea level, the volcano measures about 10,200 meters from its base on the ocean floor, so from base to summit it is taller than Everest.",
          wrong: ["Everest's summit, about 8,849 meters above sea level, is the highest on Earth.",
                  "Mauna Kea is a volcano in Hawaii that rises about 4,207 meters above sea level.",
                  "Both Mauna Kea and Everest are mountains, but Everest rises higher above sea level."],
          "Only this choice explains the base-to-summit measurement that makes Mauna Kea the taller one."),
        q(.rhetoricalSynthesis,
          notesIntro + "• Honeybees perform a \"waggle dance\" to tell hive mates where flowers are.\n• The angle of the dance shows the direction of the flowers relative to the Sun.\n• Some ants lay down chemical trails that lead nestmates to food.\n• Both behaviors let one insect share the location of food with others in its colony.",
          "The student wants to emphasize a similarity between honeybees and some ants. Which choice most effectively uses relevant information from the notes to accomplish this goal?",
          right: "Honeybees and some ants can both share the location of food with their colonies: bees perform a waggle dance, and ants lay chemical trails.",
          wrong: ["Honeybees use the angle of their waggle dance to show the direction of flowers relative to the Sun.",
                  "Unlike honeybees, some ants lay down chemical trails.",
                  "Ants lay chemical trails, which work very differently from dances."],
          "This choice states what the two insects have in common; the others stress one insect or a difference."),
    ]
}
