import AppSupport

extension Assistant {
    /// What Settings › Assistant says: whether it is on, which agent, with which models, told what.
    struct Configuration: Equatable {
        var isOn: Bool
        var agent: AssistantAgent
        var flashModel: String?
        var carefulModel: String?
        var topicPrompt: String
        var repliesPrompt: String
        var pace: AssistantPace
        var keepsTopic: Bool
        var aboutYou: String
        var readsEarlierCalls: Bool
        var savesNotes: Bool

        static var current: Configuration {
            Configuration(
                isOn: AppSettings.assistantIsOn,
                agent: AppSettings.assistantAgent,
                flashModel: AppSettings.assistantModel(for: .flash),
                carefulModel: AppSettings.assistantModel(for: .careful),
                topicPrompt: AppSettings.assistantTopicPrompt,
                repliesPrompt: AppSettings.assistantRepliesPrompt,
                pace: AppSettings.assistantPace,
                keepsTopic: AppSettings.assistantKeepsTopic,
                aboutYou: AppSettings.assistantAboutYou,
                readsEarlierCalls: AppSettings.assistantReadsEarlierCalls,
                savesNotes: AppSettings.assistantSavesNotes
            )
        }

        func model(for tier: AssistantTier) -> String? {
            tier == .flash ? flashModel : carefulModel
        }
    }
}
