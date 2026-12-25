import Foundation

/// Tolerant JSON access. The sources are undocumented, so a missing or changed key gives nil, never a crash.
package typealias JSONObject = [String: Any]

package func parseObject(_ data: Data) -> JSONObject? {
  (try? JSONSerialization.jsonObject(with: data)) as? JSONObject
}

/// Sorted keys and no escaped slashes, so equal values give equal bytes.
package func canonicalJSON(_ value: Any) -> Data? {
  guard JSONSerialization.isValidJSONObject(value) else { return nil }
  return try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
}

package extension JSONObject {
  func string(_ key: String) -> String? { self[key] as? String }
  func object(_ key: String) -> JSONObject? { self[key] as? JSONObject }
  func objects(_ key: String) -> [JSONObject] { self[key] as? [JSONObject] ?? [] }
}
