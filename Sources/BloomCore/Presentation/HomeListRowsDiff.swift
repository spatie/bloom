/// Whether Home's rows may skip SwiftUI's row by row diff. Out of sight nothing is drawn, so two
/// hidden lists count as the same list; a list shown on either side is compared.
public enum HomeListRowsDiff {
    public static func isUnchanged(
        wasPresented: Bool, isPresented: Bool, sameContent: () -> Bool
    ) -> Bool {
        guard wasPresented || isPresented else { return true }
        return wasPresented == isPresented && sameContent()
    }
}
