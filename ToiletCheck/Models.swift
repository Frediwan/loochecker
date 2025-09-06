import Foundation
import CloudKit

// MARK: - Helper für CloudKit Database-Auswahl
enum CKErrorHelper {
    static func database(for recordID: CKRecord.ID) -> CKDatabase {
        let container = CKContainer.default()
        if recordID.zoneID.ownerName == CKCurrentUserDefaultName {
            return container.privateCloudDatabase
        } else {
            return container.sharedCloudDatabase
        }
    }
}

let APP_GROUP_ID = "group.frederikmenke.ToiletCheck"

// MARK: - Notification Names
extension Notification.Name {
    static let reloadLocationsAndToilets = Notification.Name("ReloadLocationsAndToilets")
    static let profileImageUpdated = Notification.Name("ProfileImageUpdated")
    static let navigateToStartView = Notification.Name("NavigateToStartView")
    static let profileDeleted = Notification.Name("ProfileDeleted")
    static let resetAppStorageNickname = Notification.Name("ResetAppStorageNickname")
}

// MARK: - Enums
enum Gender: String, Codable, CaseIterable {
    case male, female, unisex
}

enum PaperStatus: String, Codable, CaseIterable {
    case available, low
    
    var displayString: String {
        switch self {
        case .available: return "OK"
        case .low: return "Niedrig"
        }
    }
}

enum SoapStatus: String, Codable, CaseIterable {
    case available, low
    
    var displayString: String {
        switch self {
        case .available: return "OK"
        case .low: return "Niedrig"
        }
    }
}

// MARK: - MemberProfile
struct MemberProfile: Identifiable, Hashable, Codable {
    var id: String
    var name: String
    var userRecordID: String
    var avatar: String?
    var recordID: CKRecord.ID?
    var joinedLocationRefs: [CKRecord.Reference]?
    
    // MARK: - Codable Implementation
    enum CodingKeys: String, CodingKey {
        case id, name, userRecordID, avatar
        // recordID und joinedLocationRefs werden nicht encodiert/decodiert
    }
    
    init(id: String, name: String, userRecordID: String, avatar: String? = nil, recordID: CKRecord.ID? = nil, joinedLocationRefs: [CKRecord.Reference]? = nil) {
        self.id = id
        self.name = name
        self.userRecordID = userRecordID
        self.avatar = avatar
        self.recordID = recordID
        self.joinedLocationRefs = joinedLocationRefs
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        userRecordID = try container.decode(String.self, forKey: .userRecordID)
        avatar = try container.decodeIfPresent(String.self, forKey: .avatar)
        recordID = nil // recordID wird nicht aus JSON geladen
        joinedLocationRefs = nil // joinedLocationRefs wird nicht aus JSON geladen
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(userRecordID, forKey: .userRecordID)
        try container.encodeIfPresent(avatar, forKey: .avatar)
        // recordID und joinedLocationRefs werden nicht encodiert
    }
    
    init?(record: CKRecord) {
        guard let userRecordID = record["userRecordID"] as? String,
              let name = record["name"] as? String else {
            return nil
        }
        
        self.id = userRecordID
        self.name = name
        self.avatar = record["avatar"] as? String
        self.userRecordID = userRecordID
        self.recordID = record.recordID
        self.joinedLocationRefs = record["joinedLocationRefs"] as? [CKRecord.Reference]
    }
    
    func toCKRecord() -> CKRecord {
        let record: CKRecord
        if let recordID = self.recordID {
            record = CKRecord(recordType: "UserProfile", recordID: recordID)
        } else {
            // UserProfile ist in _defaultZone
            let defaultZoneID = CKRecordZone.ID(zoneName: "_defaultZone", ownerName: CKCurrentUserDefaultName)
            let newRecordID = CKRecord.ID(recordName: userRecordID, zoneID: defaultZoneID)
            record = CKRecord(recordType: "UserProfile", recordID: newRecordID)
        }
        record["name"] = name
        if let avatar = avatar {
            record["avatar"] = avatar
        }
        record["userRecordID"] = userRecordID
        if let joinedLocationRefs = joinedLocationRefs {
            record["joinedLocationRefs"] = joinedLocationRefs
        }
        return record
    }
}

// MARK: - LocationProfile
struct LocationProfile: Identifiable, Hashable, Codable {
    var id: String
    var name: String
    var adress: String
    var icon: String?
    var isOwn: Bool
    var isShared: Bool
    var owner: MemberProfile?
    var members: [MemberProfile]
    var toilets: [Toilet]
    var recordID: CKRecord.ID?
    var invitationCode: String
    
    // MARK: - Codable Implementation
    enum CodingKeys: String, CodingKey {
        case id, name, adress, icon, isOwn, isShared, owner, members, toilets, invitationCode
        // recordID wird nicht encodiert/decodiert
    }
    
    init(id: String, name: String, adress: String, icon: String? = nil, isOwn: Bool, isShared: Bool, owner: MemberProfile? = nil, members: [MemberProfile] = [], toilets: [Toilet] = [], recordID: CKRecord.ID? = nil, invitationCode: String = "") {
        self.id = id
        self.name = name
        self.adress = adress
        self.icon = icon
        self.isOwn = isOwn
        self.isShared = isShared
        self.owner = owner
        self.members = members
        self.toilets = toilets
        self.recordID = recordID
        self.invitationCode = invitationCode
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        adress = try container.decode(String.self, forKey: .adress)
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
        isOwn = try container.decode(Bool.self, forKey: .isOwn)
        isShared = try container.decode(Bool.self, forKey: .isShared)
        owner = try container.decodeIfPresent(MemberProfile.self, forKey: .owner)
        members = try container.decode([MemberProfile].self, forKey: .members)
        toilets = try container.decode([Toilet].self, forKey: .toilets)
        invitationCode = try container.decode(String.self, forKey: .invitationCode)
        recordID = nil // recordID wird nicht aus JSON geladen
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(adress, forKey: .adress)
        try container.encodeIfPresent(icon, forKey: .icon)
        try container.encode(isOwn, forKey: .isOwn)
        try container.encode(isShared, forKey: .isShared)
        try container.encodeIfPresent(owner, forKey: .owner)
        try container.encode(members, forKey: .members)
        try container.encode(toilets, forKey: .toilets)
        try container.encode(invitationCode, forKey: .invitationCode)
        // recordID wird nicht encodiert
    }
    
    
    init(record: CKRecord, owner: MemberProfile? = nil, members: [MemberProfile] = [], toilets: [Toilet] = []) {
        self.id = record.recordID.recordName
        self.name = record["name"] as? String ?? ""
        self.adress = record["adress"] as? String ?? ""
        self.icon = record["icon"] as? String
        let isOwnInt = record["isOwn"] as? Int64 ?? 0
        self.isOwn = isOwnInt != 0
        let isSharedInt = record["isShared"] as? Int64 ?? 0
        self.isShared = isSharedInt != 0
        
        if let owner = owner {
            self.owner = owner
        } else if let ownerRef = record["ownerRef"] as? CKRecord.Reference {
            let ownerName = record["ownerName"] as? String ?? ""
            let ownerUserRecordID = ownerRef.recordID.recordName
            self.owner = MemberProfile(id: ownerUserRecordID, name: ownerName, userRecordID: ownerUserRecordID)
        } else {
            self.owner = nil
        }
        
        if let ownerRef = record["ownerRef"] as? CKRecord.Reference {
            let currentUserRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
            self.isOwn = (ownerRef.recordID.recordName == currentUserRecordID)
        } else {
            self.isOwn = false
        }
        
        self.members = members
        self.toilets = toilets
        self.recordID = record.recordID
        self.invitationCode = record["invitationCode"] as? String ?? ""
    }
    
    func toCKRecord(ownerRef: CKRecord.Reference?, memberRefs: [CKRecord.Reference], toiletRefs: [CKRecord.Reference]) -> CKRecord {
        let record: CKRecord
        if let recordID = self.recordID {
            record = CKRecord(recordType: "LocationProfile", recordID: recordID)
        } else {
            // LocationProfile ist in LocationsZone
            let locationsZoneID = CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)
            let newRecordID = CKRecord.ID(recordName: id, zoneID: locationsZoneID)
            record = CKRecord(recordType: "LocationProfile", recordID: newRecordID)
        }
        record["name"] = name
        record["adress"] = adress
        if let icon = icon { record["icon"] = icon }
        record["isOwn"] = isOwn ? 1 : 0
        record["isShared"] = isShared ? 1 : 0
        if let ownerRef = ownerRef { record["owner"] = ownerRef }
        record["members"] = memberRefs
        record["toilets"] = toiletRefs
        record["invitationCode"] = invitationCode
        return record
    }
}

// MARK: - Toilet
struct Toilet: Identifiable, Hashable, Codable {
    var id: String
    var name: String
    var genderINT: Int
    var isAvailable: Bool
    var paperINT: Int
    var soapINT: Int
    var location: LocationProfile?
    var recordID: CKRecord.ID?
    
    // MARK: - Codable Implementation
    enum CodingKeys: String, CodingKey {
        case id, name, genderINT, isAvailable, paperINT, soapINT, location
        // recordID wird nicht encodiert/decodiert
    }
    
    var gender: Gender {
        Gender(rawValue: Gender.allCases[safe: genderINT]?.rawValue ?? "unisex") ?? .unisex
    }
    var paper: PaperStatus {
        PaperStatus.allCases[safe: paperINT] ?? .available
    }
    var soap: SoapStatus {
        SoapStatus.allCases[safe: soapINT] ?? .available
    }
    
    init(id: String, name: String, genderINT: Int, isAvailable: Bool, paperINT: Int, soapINT: Int, location: LocationProfile? = nil, recordID: CKRecord.ID? = nil) {
        self.id = id
        self.name = name
        self.genderINT = genderINT
        self.isAvailable = isAvailable
        self.paperINT = paperINT
        self.soapINT = soapINT
        self.location = location
        self.recordID = recordID
    }
    
    init(record: CKRecord, location: LocationProfile? = nil) {
        self.id = record.recordID.recordName
        self.name = record["name"] as? String ?? ""
        self.genderINT = record["genderINT"] as? Int ?? 2
        self.isAvailable = (record["isAvailable"] as? Int ?? 1) != 0
        self.paperINT = record["paperINT"] as? Int ?? 0
        self.soapINT = record["soapINT"] as? Int ?? 0
        self.location = location
        self.recordID = record.recordID
    }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        genderINT = try container.decode(Int.self, forKey: .genderINT)
        isAvailable = try container.decode(Bool.self, forKey: .isAvailable)
        paperINT = try container.decode(Int.self, forKey: .paperINT)
        soapINT = try container.decode(Int.self, forKey: .soapINT)
        location = try container.decodeIfPresent(LocationProfile.self, forKey: .location)
        recordID = nil // recordID wird nicht aus JSON geladen
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(genderINT, forKey: .genderINT)
        try container.encode(isAvailable, forKey: .isAvailable)
        try container.encode(paperINT, forKey: .paperINT)
        try container.encode(soapINT, forKey: .soapINT)
        try container.encodeIfPresent(location, forKey: .location)
        // recordID wird nicht encodiert
    }
    
    func toCKRecord(locationRef: CKRecord.Reference?) -> CKRecord {
        let record: CKRecord
        if let recordID = self.recordID {
            record = CKRecord(recordType: "Toilet", recordID: recordID)
        } else {
            // Toilet ist in LocationsZone
            let locationsZoneID = CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)
            let newRecordID = CKRecord.ID(recordName: id, zoneID: locationsZoneID)
            record = CKRecord(recordType: "Toilet", recordID: newRecordID)
        }
        record["name"] = name
        record["genderINT"] = genderINT
        record["isAvailable"] = isAvailable
        record["paperINT"] = paperINT
        record["soapINT"] = soapINT
        if let locationRef = locationRef { record["location"] = locationRef }
        return record
    }
}

// MARK: - Cache-Versionierung
struct CacheHeader: Codable {
    let version: Int
    let createdAt: Date
}

struct CachedPayload: Codable {
    let header: CacheHeader
    let locations: [CachedLocation]
}

// MARK: - Cache-Strukturen für Parent-Child Beziehungen
struct CachedLocation: Codable, Identifiable {
    let id: String
    let name: String
    let adress: String
    let icon: String?
    let isOwn: Bool
    let isShared: Bool
    let invitationCode: String
    let recordIDString: String?
    let toilets: [CachedToilet]
}

struct CachedToilet: Codable, Identifiable {
    let id: String
    let name: String
    let genderINT: Int
    let isAvailable: Bool
    let paperINT: Int
    let soapINT: Int
    let recordIDString: String?
    let parentLocationID: String
}

// Hilfserweiterung für sicheren Array-Zugriff
extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}