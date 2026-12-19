import AppKit
import SwiftUI

struct RegionFields: View {
    @Binding var region: Region
    var saved: Preferences?

    var body: some View {
        HStack(spacing: 7) {
            Text("Size").foregroundStyle(.secondary)
            number("Width", region.frame.width) { region.resize(width: $0) }
            Text("×").foregroundStyle(.secondary)
            number("Height", region.frame.height) { region.resize(height: $0) }
            Text("Position").foregroundStyle(.secondary).padding(.leading, 5)
            number("Left", region.frame.minX) { region.move(x: $0) }
            number("Top", region.frame.minY) { region.move(y: $0) }
            Menu {
                Button("Any") { region.lock(nil) }
                ForEach(Aspect.allCases.dropFirst(), id: \.self) { aspect in
                    Button(aspect.rawValue) { region.lock(aspect.ratio) }
                }
                Divider()
                Button("Custom Ratio…") {
                    guard let ratio = prompt("Custom Aspect Ratio", initial: "16:9", action: "Apply") else { return }
                    let parts = ratio.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                    guard parts.count == 2, parts.allSatisfy({ (1...9999).contains($0) }),
                          ratio.split(separator: ":").count == 2 else { return report(Issue("Enter two positive numbers, like 16:9.")) }
                    region.lock(Double(parts[0]) / Double(parts[1]))
                }
            } label: {
                Text(region.ratio == nil ? "Any" : Aspect.allCases.first { $0.ratio == region.ratio }?.rawValue ?? "Custom")
            }
            .frame(width: 82)
            if let saved {
                Menu("Saved") {
                    if saved.options.dimensions.isEmpty { Text("No saved sizes") }
                    ForEach(saved.options.dimensions, id: \.self) { size in
                        Button(size.dimensions) { apply(size) }
                    }
                    Divider()
                    Button("Save Current Dimensions") {
                        if !saved.options.dimensions.contains(region.frame.size) { saved.options.dimensions.append(region.frame.size) }
                    }
                    .disabled(saved.options.dimensions.contains(region.frame.size))
                    if !saved.options.dimensions.isEmpty {
                        Menu("Remove") {
                            ForEach(saved.options.dimensions, id: \.self) { size in
                                Button(size.dimensions) { saved.options.dimensions.removeAll { $0 == size } }
                            }
                        }
                    }
                }
                .fixedSize()
            }
        }
        .font(.callout)
        .lineLimit(1)
    }

    private func number(_ title: String, _ value: CGFloat, apply: @escaping (CGFloat) -> Void) -> some View {
        TextField(title, value: Binding(get: { Int(value.rounded()) }, set: { number in
            if number >= 0 { apply(CGFloat(number)) }
        }), format: .number.grouping(.never))
        .monospacedDigit()
        .multilineTextAlignment(.center)
        .textFieldStyle(.roundedBorder)
        .frame(width: 51)
        .accessibilityLabel(title)
        .help(title)
    }

    private func apply(_ size: CGSize) {
        let scale = min(1, region.bounds.width / size.width, region.bounds.height / size.height)
        let fitted = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        if scale < 1, !confirm("Fit this size to the display?", "The selection will be \(fitted.dimensions) pt.", action: "Fit") { return }
        region.ratio = nil
        region.frame = CGRect(origin: region.frame.origin, size: fitted).within(region.bounds)
    }
}
