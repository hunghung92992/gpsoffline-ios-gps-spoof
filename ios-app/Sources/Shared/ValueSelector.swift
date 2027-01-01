// ValueSelector.swift — Reusable slider row with label and formatted value.

import SwiftUI

/// Labeled slider for numeric values (speed, radius, etc.)
public struct ValueSelector: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var unit: String = ""

    public init(_ title: String,
                value: Binding<Double>,
                range: ClosedRange<Double>,
                step: Double,
                unit: String = "") {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.unit = unit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(value)) \(unit)")
                    .foregroundColor(.secondary)
            }
            Slider(value: Binding(
                get: { value },
                set: { newValue in
                    let stepped = (newValue / step).rounded() * step
                    value = stepped
                }
            ), in: range)
        }
    }
}

/// Reusable labeled row for read-only values.
public struct LabeledContent: View {
    let label: String
    let value: String

    public init(_ label: String, value: String) {
        self.label = label
        self.value = value
    }

    public var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundColor(.secondary)
        }
    }
}