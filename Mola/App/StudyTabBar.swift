extension StudyTab {
    var title: String {
        switch self {
        case .learn: "基础学习"
        case .professional: "专业"
        case .daily: "每日"
        case .profile: "我的"
        }
    }

    var icon: String {
        switch self {
        case .learn: "book"
        case .professional: "square.and.pencil"
        case .daily: "sun.max"
        case .profile: "person"
        }
    }
}
