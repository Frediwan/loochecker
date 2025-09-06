import SwiftUI
import CloudKit

// Dummy-Daten für eigene Orte (sollte später aus Model/CloudKit kommen)
let myLocationNames = ["Home", "Office", "Gym"]

struct AddLocationView: View {
    @Environment(\.presentationMode) var presentationMode
    @State private var locationName = ""
    @State private var toiletName = ""
    @State private var selectedType: Gender? = nil
    @State private var toilets: [(String, Gender?)] = [("", nil as Gender?)]
    @State private var selectedLocation: String? = nil
    @State private var allLocations: [LocationProfile] = []
    @State private var showDuplicateError = false
    @AppStorage("nickname") private var nickname: String = ""
    
    var isDuplicate: Bool {
        !locationName.isEmpty && allLocations.map { $0.name }.contains(locationName)
    }
    var canCreate: Bool {
        !locationName.isEmpty && !isDuplicate && toilets.allSatisfy { !$0.0.isEmpty && $0.1 != nil }
    }
    var canAddToExisting: Bool {
        selectedLocation != nil && !toiletName.isEmpty && selectedType != nil
    }
    
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Header
                HStack {
                    // Button(action: { presentationMode.wrappedValue.dismiss() }) {
                    //     Image(systemName: "xmark")
                    //         .font(.title2)
                    //         .foregroundColor(.black)
                    // }
                    Spacer()
                    Text("Neuen Standort hinzufügen")
                        .font(.title2)
                        .bold()
                    Spacer()
                    Color.clear.frame(width: 24)
                }
                .padding(.top, 24)
                .padding(.horizontal)
                
                // Standortname
                VStack(alignment: .leading, spacing: 8) {
                    Text("Standortname")
                        .font(.headline)
                    TextField("Name des Standorts", text: $locationName)
                        .padding()
                        .background(Color(.systemGray6))
                        .cornerRadius(20)
                }
                .padding(.horizontal)

                if showDuplicateError {
                    Text("Ein Standort mit diesem Namen existiert bereits.")
                        .foregroundColor(.red)
                        .padding(.horizontal)
                }
                
                Spacer()
                
                Button(action: {
                    if allLocations.map({ $0.name.lowercased() }).contains(locationName.lowercased()) {
                        showDuplicateError = true
                    } else {
                        showDuplicateError = false
                        // Erstelle ein MemberProfile für den Besitzer
                        let userRecordID = UserDefaults.standard.string(forKey: "userRecordID") ?? ""
                        let ownerMember = MemberProfile(
                            id: userRecordID,
                            name: nickname,
                            userRecordID: userRecordID
                        )
                        
                        let location = LocationProfile(
                            id: UUID().uuidString,
                            name: locationName,
                            adress: "",
                            icon: nil,
                            isOwn: true,
                            isShared: false, // Neue Locations sind standardmäßig nicht geteilt
                            owner: ownerMember,
                            members: [],
                            toilets: [],
                            recordID: nil,
                            invitationCode: randomInvitationCode()
                        )
                        print("[DEBUG] Neue Location erstellt: \(location.name) mit ID \(location.id)")
                        
                        // Füge die Location sofort zum lokalen Cache hinzu
                        var cached = AppData.shared.prefetchedLocations ?? CloudKitManager.shared.loadCachedLocations() ?? []
                        if !cached.contains(where: { $0.id == location.id }) {
                            cached.append(location)
                            print("[DEBUG] Location zum lokalen Cache hinzugefügt")
                            AppData.shared.prefetchedLocations = cached
                            CloudKitManager.shared.cacheLocations(cached)
                        }
                        
                        // Speichere dann in CloudKit
                        CloudKitManager.shared.saveLocation(location) { success in
                            if success {
                                print("[DEBUG] Location erfolgreich in CloudKit gespeichert")
                                // Aktualisiere die Übersicht
                                NotificationCenter.default.post(name: Notification.Name("ReloadLocationsAndToilets"), object: nil)
                                // Schließe das Sheet
                                presentationMode.wrappedValue.dismiss()
                            } else {
                                print("[DEBUG] Fehler beim Speichern der Location in CloudKit")
                            }
                        }
                    }
                }) {
                    Text("Standort erstellen")
                        .foregroundColor(.white)
                        .font(.title3)
                        .bold()
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(locationName.isEmpty ? Color.gray : Color.black)
                        .cornerRadius(32)
                }
                .padding(.horizontal)
                .padding(.bottom, 24)
                .disabled(locationName.isEmpty)
            }
        }
        .onAppear {
            CloudKitManager.shared.fetchLocations { locations in
                DispatchQueue.main.async {
                    self.allLocations = locations
                }
            }
        }
    }
}

func randomInvitationCode(length: Int = 6) -> String {
    let chars = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
    return String((0..<length).map { _ in chars.randomElement()! })
}

#Preview {
    AddLocationView()
} 