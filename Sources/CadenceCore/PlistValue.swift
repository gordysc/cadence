import Foundation

/// One value in a property list, as a Swift enum.
///
/// `PropertyListSerialization` hands back `Any`, which is neither `Sendable`
/// nor `Equatable`. Converting it once into this enum, at the edge, lets the
/// rest of the code compare and pass plists around safely. An `indirect`
/// enum is not needed: arrays and dictionaries already store their elements
/// on the heap, so the recursion has a fixed size.
public enum PlistValue: Hashable, Sendable {
    /// A `<string>`.
    case string(String)
    /// An `<integer>`.
    case integer(Int)
    /// A `<real>`.
    case real(Double)
    /// A `<true/>` or `<false/>`.
    case bool(Bool)
    /// A `<date>`.
    case date(Date)
    /// A `<data>` blob.
    case data(Data)
    /// An `<array>`.
    case array([PlistValue])
    /// A `<dict>`.
    case dictionary([String: PlistValue])

    /// Converts a value from `PropertyListSerialization` into a `PlistValue`.
    ///
    /// - Parameter any: An object Foundation decoded from a plist.
    /// - Returns: The value, or `nil` if the object isn't a plist type.
    public init?(any: Any) {
        // Order matters: Foundation bridges plist booleans and numbers to
        // `NSNumber`, so a `Bool` check alone would also match `1` and `0`.
        // `CFGetTypeID` tells a real boolean apart from a number.
        switch any {
        case let string as String:
            self = .string(string)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                self = .real(number.doubleValue)
            } else {
                self = .integer(number.intValue)
            }
        case let date as Date:
            self = .date(date)
        case let data as Data:
            self = .data(data)
        case let array as [Any]:
            // `compactMap` drops elements that fail to convert. Real plists
            // only hold plist types, so nothing is lost in practice.
            self = .array(array.compactMap { PlistValue(any: $0) })
        case let dictionary as [String: Any]:
            self = .dictionary(dictionary.compactMapValues { PlistValue(any: $0) })
        default:
            return nil
        }
    }

    /// The value as a Foundation object that `PropertyListSerialization` can write.
    public var foundationObject: Any {
        switch self {
        case .string(let value): value
        case .integer(let value): value
        case .real(let value): value
        case .bool(let value): value
        case .date(let value): value
        case .data(let value): value
        case .array(let values): values.map(\.foundationObject)
        case .dictionary(let values): values.mapValues(\.foundationObject)
        }
    }

    // Typed accessors. Each returns `nil` when the value holds another type,
    // so callers can write `dict["Label"]?.string` and get an Optional.

    /// The string, if this is a `.string`.
    public var string: String? {
        if case .string(let value) = self { value } else { nil }
    }

    /// The integer, if this is an `.integer` (or a whole `.real`).
    public var integer: Int? {
        switch self {
        case .integer(let value): value
        case .real(let value) where value == value.rounded(): Int(value)
        default: nil
        }
    }

    /// The boolean, if this is a `.bool`.
    public var bool: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }

    /// The elements, if this is an `.array`.
    public var array: [PlistValue]? {
        if case .array(let value) = self { value } else { nil }
    }

    /// The entries, if this is a `.dictionary`.
    public var dictionary: [String: PlistValue]? {
        if case .dictionary(let value) = self { value } else { nil }
    }

    /// The elements as strings, if this is an array of strings.
    public var strings: [String]? {
        array?.compactMap(\.string)
    }
}

/// Reads and writes whole plist files as `[String: PlistValue]`.
public enum PlistCoding {
    /// An error from reading or writing a plist.
    public enum Failure: Error, LocalizedError {
        /// The file parsed, but its top level isn't a dictionary.
        case notADictionary

        /// A message for alerts.
        public var errorDescription: String? {
            "The property list's top level isn't a dictionary."
        }
    }

    /// Decodes plist bytes (XML, binary or the old ASCII format).
    ///
    /// - Parameter data: The file's bytes.
    /// - Returns: The top-level dictionary.
    /// - Throws: A parse error, or ``Failure/notADictionary``.
    public static func decode(_ data: Data) throws -> [String: PlistValue] {
        let object = try PropertyListSerialization.propertyList(from: data, format: nil)
        // `guard case` unwraps the enum and exits early if the shape is wrong.
        guard case .dictionary(let dictionary)? = PlistValue(any: object) else {
            throw Failure.notADictionary
        }
        return dictionary
    }

    /// Encodes a dictionary as an XML plist, the format people can read and diff.
    ///
    /// - Parameter dictionary: The top-level dictionary.
    /// - Returns: The XML bytes.
    /// - Throws: An encoding error.
    public static func encode(_ dictionary: [String: PlistValue]) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: PlistValue.dictionary(dictionary).foundationObject,
            format: .xml,
            options: 0
        )
    }
}
