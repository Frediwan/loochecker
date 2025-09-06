import SwiftUI
import UIKit
import CloudKit

// KeyboardAdaptive Modifier
struct KeyboardAdaptive: ViewModifier {
    @State private var keyboardHeight: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .padding(.bottom, keyboardHeight)
            .onAppear {
                NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { notification in
                    let keyboardFrame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect ?? .zero
                    keyboardHeight = keyboardFrame.height
                }
                
                NotificationCenter.default.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { _ in
                    keyboardHeight = 0
                }
            }
    }
}

extension View {
    func keyboardAdaptive() -> some View {
        ModifiedContent(content: self, modifier: KeyboardAdaptive())
    }
}

struct ToiletsView: View {
    var location: LocationProfile
    var mainViewModel: MainViewModel
    @StateObject private var viewModel = ToiletsViewModel()
    @Environment(\.dismiss) var dismiss
    @State private var editToilet: Toilet? = nil
    @State private var showingToiletSheet = false
    
    var body: some View {
        VStack(spacing: 16) {
            // Header
            HStack {
                Text("Toiletten verwalten für \(location.name)")
                    .font(.title2)
                    .bold()
                Spacer()
                Button("Fertig") {
                    dismiss()
                }
            }
            .padding(.horizontal)
            .padding(.top, 16)
            
            if viewModel.toilets.isEmpty {
                // Empty State
                VStack(spacing: 12) {
                    Image(systemName: "toilet")
                        .font(.system(size: 50))
                        .foregroundColor(.gray)
                    Text("Keine Toiletten vorhanden")
                        .font(.headline)
                    Text("Füge eine neue Toilette hinzu")
                        .font(.subheadline)
                        .foregroundColor(.gray)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            } else {
                // Toiletten Liste
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(viewModel.toilets) { toilet in
                            ToiletCard(
                                toilet: toilet,
                                onEdit: {
                                    editToilet = toilet
                                    showingToiletSheet = true
                                },
                                onDelete: {
                                    viewModel.deleteToilet(toilet, locationID: location.id)
                                }
                            )
                        }
                    }
                    .padding(.horizontal)
                }
            }
            
            Spacer()
            
            // Hinzufügen Button
            Button(action: {
                editToilet = nil
                showingToiletSheet = true
            }) {
                HStack {
                    Image(systemName: "plus")
                    Text("Neue Toilette hinzufügen")
                }
                .frame(maxWidth: .infinity)
                .padding()
                .background(Color.blue)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
            .padding(.horizontal)
        }
        .sheet(item: $editToilet) { toilet in
            ToiletFormSheet(
                location: location,
                toilet: toilet,
                onSave: { updatedToilet in
                    viewModel.updateToilet(updatedToilet, locationID: location.id)
                    editToilet = nil
                }
            )
            .presentationDetents([.height(280)])
        }
        .sheet(isPresented: Binding(
            get: { editToilet == nil && showingToiletSheet },
            set: { showingToiletSheet = $0 }
        )) {
            ToiletFormSheet(
                location: location,
                toilet: nil,
                onSave: { toilet in
                    viewModel.addToilet(toilet, locationID: location.id)
                    showingToiletSheet = false
                }
            )
            .presentationDetents([.height(280)])
        }
        .onAppear {
            viewModel.setMainViewModel(mainViewModel)
            viewModel.fetchToilets(for: location.id)
        }
    }
}

struct ToiletFormSheet: View {
    let location: LocationProfile
    let toilet: Toilet?
    let onSave: (Toilet) -> Void
    
    @Environment(\.dismiss) var dismiss
    @State private var name: String = ""
    @State private var genderINT: Int = 0
    @FocusState private var isNameFocused: Bool
    
    init(location: LocationProfile, toilet: Toilet? = nil, onSave: @escaping (Toilet) -> Void) {
        self.location = location
        self.toilet = toilet
        self.onSave = onSave
        _name = State(initialValue: toilet?.name ?? "")
        _genderINT = State(initialValue: toilet?.genderINT ?? 0)
    }
    
    var body: some View {
        VStack(spacing: 20) {
            // Header
            HStack {
                Button("Abbrechen") {
                    dismiss()
                }
                Spacer()
                Text(toilet == nil ? "Neue Toilette" : "Toilette bearbeiten")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal)
            
            // Content
            VStack(spacing: 16) {
                // Name Textfeld
                TextField("Name der Toilette", text: $name)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .focused($isNameFocused)
                    .padding(.horizontal)
                
                // Gender Picker
                Picker("", selection: $genderINT) {
                    Text("Männer").tag(0)
                    Text("Frauen").tag(1)
                    Text("Unisex").tag(2)
                }
                .pickerStyle(SegmentedPickerStyle())
                .padding(.horizontal)
                
                // Hinzufügen Button
                Button(action: {
                    let newToilet = Toilet(
                        id: toilet?.id ?? UUID().uuidString,
                        name: name,
                        genderINT: genderINT,
                        isAvailable: toilet?.isAvailable ?? true,
                        paperINT: toilet?.paperINT ?? 0,
                        soapINT: toilet?.soapINT ?? 0,
                        recordID: toilet?.recordID
                    )
                    onSave(newToilet)
                }) {
                    Text(toilet == nil ? "Hinzufügen" : "Speichern")
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(name.isEmpty ? Color.gray.opacity(0.3) : Color.blue)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
                .disabled(name.isEmpty)
                .padding(.horizontal)
            }
            
            Spacer()
        }
        .padding(.top)
        .background(Color(.systemGroupedBackground))
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                isNameFocused = true
            }
        }
    }
}

struct ToiletCard: View {
    let toilet: Toilet
    let onEdit: () -> Void
    let onDelete: () -> Void
    
    var body: some View {
        HStack {
            // Name und Status
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(toilet.name)
                        .font(.headline)
                    Text(toilet.gender == .male ? "Männer" : 
                         toilet.gender == .female ? "Frauen" : "Unisex")
                        .font(.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.gray.opacity(0.1))
                        .cornerRadius(4)
                }
                HStack(spacing: 12) {
                    StatusIndicator(
                        icon: "paper-\(toilet.paperINT == 0 ? "green" : "red")",
                        text: toilet.paperINT == 0 ? "Papier OK" : "Kein Papier"
                    )
                    StatusIndicator(
                        icon: "soap-\(toilet.soapINT == 0 ? "green" : "red")",
                        text: toilet.soapINT == 0 ? "Seife OK" : "Keine Seife"
                    )
                }
            }
            
            Spacer()
            
            // Aktions-Buttons
            HStack(spacing: 16) {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .foregroundColor(.blue)
                }
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .foregroundColor(.red)
                }
            }
        }
        .padding()
        .background(Color(.systemBackground))
        .cornerRadius(12)
        .shadow(color: Color.black.opacity(0.05), radius: 5, x: 0, y: 2)
    }
}

struct StatusIndicator: View {
    let icon: String
    let text: String
    
    var body: some View {
        HStack(spacing: 4) {
            Image(icon)
                .resizable()
                .frame(width: 16, height: 16)
            Text(text)
                .font(.caption)
                .foregroundColor(.gray)
        }
    }
}

struct ToiletsView_Previews: PreviewProvider {
    static var previews: some View {
        let dummyOwner = MemberProfile(
            id: "test-user-id",
            name: "TestUser",
            userRecordID: "test-user-id"
        )
        
        let dummyLocation = LocationProfile(
            id: "1",
            name: "Test Location",
            adress: "Teststraße 1",
            icon: nil,
            isOwn: true,
            isShared: false, // Dummy-Location ist nicht geteilt
            owner: dummyOwner,
            members: [],
            toilets: [],
            recordID: nil,
            invitationCode: "ABC123"
        )
        ToiletsView(location: dummyLocation, mainViewModel: MainViewModel())
    }
} 

// MARK: - ToiletsViewModel
class ToiletsViewModel: ObservableObject {
    @Published var toilets: [Toilet] = []
    private let recordType = "Toilet"
    private let privateDB = CKContainer.default().privateCloudDatabase
    private let sharedDB = CKContainer.default().sharedCloudDatabase
    private weak var mainViewModel: MainViewModel?
    
    func setMainViewModel(_ mainViewModel: MainViewModel) {
        self.mainViewModel = mainViewModel
    }

    func fetchToilets(for locationID: String) {
        print("[DEBUG] fetchToilets: Starte Laden für Location ID: \(locationID)")
        
        // NEU: Verwende Parent-Reference statt locationID-Feld
        // Zuerst Location-Record finden, dann Toilets über Parent-Reference laden
        // NEU: Verwende sichere fetch-Methode statt predicate
        // ABER ACHTUNG: Wir kennen die Zone der Location nicht - müssen sie erst finden!
        // Versuche zuerst in Private DB, dann in Shared DB
        
        // Prüfe zuerst in Private DB (alle möglichen Zonen)
        privateDB.fetch(withRecordID: CKRecord.ID(recordName: locationID, zoneID: CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName))) { locationRecord, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der Location: \(error.localizedDescription)")
                return
            }
            
            guard let locationRecord = locationRecord else {
                print("[DEBUG] Location nicht in Private DB gefunden, prüfe Shared DB")
                // Prüfe Shared DB als Fallback
                self.sharedDB.fetch(withRecordID: CKRecord.ID(recordName: locationID, zoneID: CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName))) { sharedLocationRecord, sharedError in
                    if let sharedError = sharedError {
                        print("[ERROR] Fehler beim Laden der Location aus Shared DB: \(sharedError.localizedDescription)")
                        return
                    }
                    
                    guard let sharedLocationRecord = sharedLocationRecord else {
                        print("[DEBUG] Location auch nicht in Shared DB gefunden")
                        return
                    }
                    
                    // Toilets über Parent-Reference laden
                    self.fetchToiletsByParentReference(locationRecord: sharedLocationRecord)
                }
                return
            }
            
            print("[DEBUG] Location-Record gefunden: \(locationRecord.recordID.recordName)")
            
            // Toilets über Parent-Reference laden
            self.fetchToiletsByParentReference(locationRecord: locationRecord)
        }
    }
    
    // NEU: Hilfsfunktion zum Laden von Toilets über Parent-Reference
    private func fetchToiletsByParentReference(locationRecord: CKRecord) {
        print("[DEBUG] fetchToiletsByParentReference: Starte Laden für Location: \(locationRecord["name"] ?? "Unbekannt")")
        print("[DEBUG] Location Zone: \(locationRecord.recordID.zoneID.zoneName), Owner: \(locationRecord.recordID.zoneID.ownerName)")
        
        // WICHTIG: Kein String-Feld locationID mehr verwenden—nur Parent!
        // ABER ACHTUNG: Der Predicate muss die Parent-Reference korrekt vergleichen!
        let toiletPredicate = NSPredicate(format: "parent == %@", CKRecord.Reference(recordID: locationRecord.recordID, action: .none))
        let toiletQuery = CKQuery(recordType: recordType, predicate: toiletPredicate)
        
        print("[DEBUG] Query Predicate: parent == \(locationRecord.recordID.recordName)")
        print("[DEBUG] Query Zone: \(locationRecord.recordID.zoneID.zoneName), Owner: \(locationRecord.recordID.zoneID.ownerName)")
        
        // WICHTIG: Für eigene Locations: db = privateDB, für geteilte Locations: db = sharedDB
        // Und bitte nicht „zonewide" querien—immer in der Zone der Location
        // ABER ACHTUNG: __defaultOwner__ bedeutet Private DB!
        let db: CKDatabase
        if locationRecord.recordID.zoneID.ownerName == CKCurrentUserDefaultName {
            db = privateDB
        } else if locationRecord.recordID.zoneID.ownerName == "__defaultOwner__" {
            // WICHTIG: __defaultOwner__ bedeutet, dass die Location in der Private DB ist
            db = privateDB
        } else {
            db = sharedDB
        }
        
        print("[DEBUG] Verwende Database: \(db == privateDB ? "Private" : "Shared")")
        print("[DEBUG] Suche Toilets in Zone: \(locationRecord.recordID.zoneID.zoneName), Owner: \(locationRecord.recordID.zoneID.ownerName)")
        
        // WICHTIG: Verwende die Zone der Location, nicht hardcoded LocationsZone!
        // NEU: Verwende moderne CloudKit API
        db.fetch(withQuery: toiletQuery, inZoneWith: locationRecord.recordID.zoneID, desiredKeys: nil, resultsLimit: CKQueryOperation.maximumResults) { result in
            DispatchQueue.main.async {
                switch result {
                case .success(let records):
                    let toiletRecords = records.matchResults.compactMap { try? $0.1.get() }
                    print("[DEBUG] CloudKit Query erfolgreich: \(toiletRecords.count) Toilet-Records gefunden")
                    
                    self.toilets = toiletRecords.map { record in
                        Toilet(
                            id: record.recordID.recordName,
                            name: record["name"] as? String ?? "",
                            genderINT: record["genderINT"] as? Int ?? 0,
                            isAvailable: (record["isAvailable"] as? Int ?? 1) != 0,
                            paperINT: record["paperINT"] as? Int ?? 0,
                            soapINT: record["soapINT"] as? Int ?? 0
                        )
                    }
                    
                    print("[DEBUG] \(self.toilets.count) Toilets über Parent-Reference für Location \(locationRecord["name"] ?? "Unbekannt") geladen")
                    
                case .failure(let error):
                    print("[ERROR] Fehler beim Laden der Toilets: \(error.localizedDescription)")
                    print("[ERROR] CloudKit Error Code: \(error)")
                }
            }
        }
    }

    func addToilet(_ toilet: Toilet, locationID: String) {
        print("[DEBUG] Starte Hinzufügung der Toilette: \(toilet.name) für Location: \(locationID)")
        
        // WICHTIG: ZoneID und Parent vom Location-Record übernehmen!
        // Zuerst Location-Record finden
        let locationsZoneID = CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName)
        let locationRecordID = CKRecord.ID(recordName: locationID, zoneID: locationsZoneID)
        
        privateDB.fetch(withRecordID: locationRecordID) { [self] locationRecord, error in
            if let error = error {
                print("[ERROR] Fehler beim Laden der Location: \(error.localizedDescription)")
                return
            }
            
            guard let locationRecord = locationRecord else {
                print("[ERROR] Location-Record nicht gefunden für Toilet: \(toilet.name) in LocationsZone")
                return
            }
            
            print("[DEBUG] Location-Record gefunden: \(locationRecord.recordID.recordName)")
            
            // WICHTIG: ZoneID und Parent vom Location-Record übernehmen!
            // ABER ACHTUNG: Parent und Child MÜSSEN in der gleichen Zone sein!
            let zoneID = locationRecord.recordID.zoneID
            
            let toiletID = CKRecord.ID(recordName: toilet.id, zoneID: zoneID)
            let t = CKRecord(recordType: recordType, recordID: toiletID)
            
            print("[DEBUG] Location Zone: \(locationRecord.recordID.zoneID.zoneName), Owner: \(locationRecord.recordID.zoneID.ownerName)")
            print("[DEBUG] Toilet Zone: \(zoneID.zoneName), Owner: \(zoneID.ownerName)")
            
            // PARENT-REFERENCE SETZEN (PFLICHT!) - Das ist der Schlüssel!
            // WICHTIG: Setze den Parent-Field sowohl als Property als auch als explizites Feld!
            t.parent = CKRecord.Reference(recordID: locationRecord.recordID, action: .none)
            
            // ZUSÄTZLICH: Setze den Parent-Field auch explizit als Feld (Backup)
            t["parent"] = CKRecord.Reference(recordID: locationRecord.recordID, action: .none) as CKRecordValue
            
            print("[DEBUG] Parent-Reference gesetzt für Toilet: \(toilet.name) -> Location: \(locationRecord.recordID.recordName)")
            print("[DEBUG] Toilet Zone: \(zoneID.zoneName), Owner: \(zoneID.ownerName)")
            
            // Toilet-Felder setzen
            t["name"] = toilet.name as CKRecordValue
            t["genderINT"] = toilet.genderINT as CKRecordValue
            t["isAvailable"] = toilet.isAvailable as CKRecordValue
            t["paperINT"] = toilet.paperINT as CKRecordValue
            t["soapINT"] = toilet.soapINT as CKRecordValue
            t["lastUpdate"] = Date() as CKRecordValue
            
            // WICHTIG: Auch das alte locationID Feld für Kompatibilität setzen
            t["locationID"] = locationRecord.recordID.recordName as CKRecordValue
            
            // Optimistisches Update: sofort lokal hinzufügen
            DispatchQueue.main.async {
                self.toilets.append(toilet)
            }
            
            // WICHTIG: Verwende die richtige Database basierend auf der Location-Zone
            // Aber ACHTUNG: Wenn die Location in __defaultOwner__ ist, muss die Toilette auch dort gespeichert werden!
            let db: CKDatabase
            if zoneID.ownerName == CKCurrentUserDefaultName {
                db = self.privateDB
            } else if zoneID.ownerName == "__defaultOwner__" {
                // WICHTIG: __defaultOwner__ bedeutet, dass die Location in der Private DB ist
                db = self.privateDB
            } else {
                db = self.sharedDB
            }
            
            print("[DEBUG] Verwende Database: \(db == self.privateDB ? "Private" : "Shared") für Zone: \(zoneID.zoneName), Owner: \(zoneID.ownerName)")
            
            // Mit CKModifyRecordsOperation speichern
            let operation = CKModifyRecordsOperation(recordsToSave: [t], recordIDsToDelete: nil)
            
            // WICHTIG: Debug-Ausgabe für Parent-Reference
            print("[DEBUG] Toilet Parent-Reference: \(t.parent?.recordID.recordName ?? "NIL")")
            print("[DEBUG] Toilet Parent-Zone: \(t.parent?.recordID.zoneID.zoneName ?? "NIL")")
            
            operation.modifyRecordsResultBlock = { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(_):
                        print("[DEBUG] Toilette erfolgreich gespeichert in Zone: \(zoneID.zoneName)")
                        
                        // NEU: Verwende das neue Cache-System und benachrichtige MainViewModel
                        CloudKitManager.shared.loadLocationsFromAllDatabases(useCache: false) { _ in
                            print("[DEBUG] Location-Cache nach Toiletten-Hinzufügung aktualisiert")
                            
                            // MainViewModel sofort aktualisieren, damit die UI sofort reagiert
                            DispatchQueue.main.async {
                                self.mainViewModel?.refreshAllUserLocations(useCache: false)
                            }
                        }
                        
                    case .failure(let error):
                        print("[ERROR] Fehler beim Speichern der Toilette: \(error.localizedDescription)")
                        // Bei Fehler: lokal wieder entfernen
                        if let index = self.toilets.firstIndex(where: { $0.id == toilet.id }) {
                            self.toilets.remove(at: index)
                        }
                    }
                    
                    // Nach kurzer Verzögerung nochmal aus CloudKit laden, um alles zu synchronisieren
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        self.fetchToilets(for: locationID)
                    }
                }
            }
            
            db.add(operation)
        }
    }

    func updateToilet(_ toilet: Toilet, locationID: String) {
        print("[DEBUG] updateToilet: Starte Update für Toilet: \(toilet.name)")
        
        // NEU: Verwende die richtige Database basierend auf der Record-ID
        // ABER ACHTUNG: Wir kennen die Zone der Toilette nicht - müssen sie erst finden!
        // Versuche zuerst in Private DB, dann in Shared DB
        
        // Prüfe zuerst in Private DB (alle möglichen Zonen)
        privateDB.fetch(withRecordID: CKRecord.ID(recordName: toilet.id, zoneID: CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName))) { record, error in
            if let record = record {
                print("[DEBUG] Toilet-Record in Private DB gefunden")
                
                // Aktualisiere Toilet-Felder
                record["name"] = toilet.name as CKRecordValue
                record["genderINT"] = toilet.genderINT as CKRecordValue
                record["isAvailable"] = toilet.isAvailable as CKRecordValue
                record["paperINT"] = toilet.paperINT as CKRecordValue
                record["soapINT"] = toilet.soapINT as CKRecordValue
                
                // KEIN locationID-Feld mehr - Parent-Reference bleibt bestehen
                
                self.privateDB.save(record) { _, error in
                    DispatchQueue.main.async {
                        if let error = error {
                            print("[ERROR] Fehler beim Aktualisieren der Toilette: \(error.localizedDescription)")
                        } else {
                            print("[DEBUG] Toilette erfolgreich in Private DB/LocationsZone aktualisiert")
                        }
                        self.fetchToilets(for: locationID)
                    }
                }
            } else {
                print("[DEBUG] Toilet-Record nicht in Private DB gefunden, prüfe Shared DB")
                
                // Falls nicht in Private DB, prüfe Shared DB
                self.sharedDB.fetch(withRecordID: CKRecord.ID(recordName: toilet.id, zoneID: CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName))) { sharedRecord, sharedError in
                    if let sharedRecord = sharedRecord {
                        print("[DEBUG] Toilet-Record in Shared DB gefunden")
                        
                        // Aktualisiere Toilet-Felder
                        sharedRecord["name"] = toilet.name as CKRecordValue
                        sharedRecord["genderINT"] = toilet.genderINT as CKRecordValue
                        sharedRecord["isAvailable"] = toilet.isAvailable as CKRecordValue
                        sharedRecord["paperINT"] = toilet.paperINT as CKRecordValue
                        sharedRecord["soapINT"] = toilet.soapINT as CKRecordValue
                        
                        // KEIN locationID-Feld mehr - Parent-Reference bleibt bestehen
                        
                        self.sharedDB.save(sharedRecord) { _, error in
                            DispatchQueue.main.async {
                                if let error = error {
                                    print("[ERROR] Fehler beim Aktualisieren der Toilette: \(error.localizedDescription)")
                                } else {
                                    print("[DEBUG] Toilette erfolgreich in Shared DB aktualisiert")
                                }
                                self.fetchToilets(for: locationID)
                            }
                        }
                    } else {
                        print("[ERROR] Toilet-Record weder in Private noch in Shared DB gefunden")
                        DispatchQueue.main.async {
                            self.fetchToilets(for: locationID)
                        }
                    }
                }
            }
        }
    }

    func deleteToilet(_ toilet: Toilet, locationID: String) {
        print("[DEBUG] deleteToilet: Starte Löschung für Toilet: \(toilet.name)")
        
        // NEU: Verwende die richtige Database basierend auf der Record-ID
        // ABER ACHTUNG: Wir kennen die Zone der Toilette nicht - müssen sie erst finden!
        // Versuche zuerst in Private DB, dann in Shared DB
        
        // Prüfe zuerst in Private DB (alle möglichen Zonen)
        privateDB.delete(withRecordID: CKRecord.ID(recordName: toilet.id, zoneID: CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName))) { _, error in
            if let error = error {
                print("[ERROR] Fehler beim Löschen der Toilette aus Private DB: \(error.localizedDescription)")
                // Falls nicht in Private DB, prüfe Shared DB
                self.sharedDB.delete(withRecordID: CKRecord.ID(recordName: toilet.id, zoneID: CKRecordZone.ID(zoneName: "LocationsZone", ownerName: CKCurrentUserDefaultName))) { _, sharedError in
                    DispatchQueue.main.async {
                        if let sharedError = sharedError {
                            print("[ERROR] Fehler beim Löschen der Toilette aus Shared DB: \(sharedError.localizedDescription)")
                        } else {
                            print("[DEBUG] Toilette erfolgreich aus Shared DB gelöscht")
                        }
                        self.fetchToilets(for: locationID)
                    }
                }
            } else {
                print("[DEBUG] Toilette erfolgreich aus Private DB/LocationsZone gelöscht")
                DispatchQueue.main.async {
                    self.fetchToilets(for: locationID)
                }
            }
        }
    }
} 