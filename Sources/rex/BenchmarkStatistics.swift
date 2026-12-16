import Foundation

/// Midpoint for an even number of samples, nearest rank for tail latency.
func median(_ values: [Double]?) -> Double {
    guard let values, !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let lower = sorted[(sorted.count - 1) / 2]
    return lower + (sorted[sorted.count / 2] - lower) / 2
}

func percentile(_ values: [Double], _ fraction: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    if fraction == 0.5 { return median(values) }
    let rank = Int(ceil(Double(values.count) * fraction))
    return values.sorted()[max(0, min(values.count, rank) - 1)]
}
