enum NotchHoverPolicy {
    static func shouldExpand(isExpanded: Bool, isPinned: Bool, isEditing: Bool,
                             containsExpanded: Bool, containsCollapsed: Bool, hasSuggestion: Bool = false) -> Bool {
        hasSuggestion || containsCollapsed || (isExpanded && (isPinned || isEditing || containsExpanded))
    }
}
