import SwiftUI

/// その日だけの出る時刻を選ぶシート。いつもの時刻は変わらない。
struct DepartureTimePickerSheet: View {
    let onSelect: (Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection: Date
    private let range: ClosedRange<Date>

    init(initial: Date?, now: Date = .now, onSelect: @escaping (Date) -> Void) {
        self.onSelect = onSelect
        // 分の途中で開いても、選んだ時刻が必ず範囲に入るように分単位へそろえる。
        let minute = Calendar.current.dateInterval(of: .minute, for: now)?.start ?? now
        let range = minute.addingTimeInterval(60)...minute.addingTimeInterval(TimeInterval(UsualDeparture.maxMinutesAhead * 60))
        self.range = range
        let fallback = minute.addingTimeInterval(30 * 60)
        _selection = State(initialValue: initial.flatMap { range.contains($0) ? $0 : nil } ?? fallback)
    }

    var body: some View {
        ZStack {
            LinearGradient.dewTimeSheet.ignoresSafeArea()

            VStack(spacing: 0) {
                DragHandle()

                Text(L10n.Timer.pickTimeTitle)
                    .font(.title3.weight(.bold))
                    .padding(.top, 20)
                Text(L10n.Timer.pickTimeRange)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.top, 6)

                DatePicker(L10n.Timer.pickTimeTitle, selection: $selection, in: range, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.wheel)
                    .labelsHidden()
                    .environment(\.locale, LocalizationManager.shared.locale)

                Button {
                    onSelect(selection)
                    dismiss()
                } label: {
                    Text(L10n.Timer.pickTimeUse)
                        .font(.headline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color.dewBlue, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .presentationDetents([.height(390), .large])
        .presentationDragIndicator(.hidden)
    }
}

#Preview {
    DepartureTimePickerSheet(initial: nil, onSelect: { _ in })
}
