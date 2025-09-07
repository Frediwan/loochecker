import SwiftUI

struct JoinLocationView: View {
    // Optional: Wenn vorhanden, wird das MainViewModel reaktiv aktualisiert
    var mainViewModel: MainViewModel? = nil
    @Environment(\.presentationMode) var presentationMode
    @State private var code = ""
    @State private var isLoading = false
    @State private var showError = false
    @State private var errorMessage = ""
    
    private let userDefaults = UserDefaults(suiteName: APP_GROUP_ID)
    
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // Header
            HStack {
                Spacer()
                Text("Standort beitreten")
                    .font(.title2)
                    .bold()
                Spacer()
            }
            .padding(.top, 24)
            .padding(.horizontal)
            
            VStack(spacing: 24) {
                TextField("Standortcode", text: $code)
                    .padding()
                    .background(Color(.systemGray6))
                    .cornerRadius(20)
                    .padding(.horizontal)
                    .autocapitalization(.allCharacters)

                if isLoading {
                    ProgressView()
                } else {
                    Button(action: joinAction) {
                        Text("Beitreten")
                            .foregroundColor(.white)
                            .font(.title3)
                            .bold()
                            .frame(width: 160)
                            .padding()
                            .background(Color.blue)
                            .cornerRadius(32)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .padding(.bottom, 32)
        }
        .presentationDetents([.height(300)])
        .alert(isPresented: $showError) {
            Alert(title: Text("Fehler"), message: Text(errorMessage), dismissButton: .default(Text("OK")))
        }
    }

    private func joinAction() {
        isLoading = true
        let enteredCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        
        // NEUE VERBESSERTE ARCHITEKTUR: Verwendet joinLocationViaInviteCode mit spezifischer Fehlerbehandlung
        CloudKitManager.shared.joinLocationViaInviteCode(enteredCode) { result in
            DispatchQueue.main.async {
                self.isLoading = false
                
                switch result {
                case .success(let locationID):
                    print("[DEBUG] JoinLocationView: Erfolgreich beigetreten - LocationID: \(locationID.recordName)")
                    
                    // Reaktive Aktualisierung: Lade den beigetretenen Standort und cache ihn
                    CloudKitManager.shared.fetchJoinedLocations(invitationCodes: [enteredCode]) { joined in
                        DispatchQueue.main.async {
                            // Cache die beigetretene Location
                            if let joinedLocation = joined.first {
                                self.cacheJoinedLocation(joinedLocation)
                            }
                            
                            // Aktualisiere das MainViewModel sofort
                            if let vm = self.mainViewModel {
                                let existing = Set(vm.allUserLocations.map { $0.id })
                                let toAdd = joined.filter { !existing.contains($0.id) }
                                if !toAdd.isEmpty {
                                    vm.allUserLocations = vm.allUserLocations + toAdd
                                    print("[DEBUG] JoinLocationView: \(toAdd.count) neue Locations zum MainViewModel hinzugefügt")
                                }
                            }
                            
                            // WICHTIG: Lade alle Daten neu, um die UI zu aktualisieren
                            if let vm = self.mainViewModel {
                                vm.loadAllUserLocations()
                                vm.loadData()
                            }
                            
                            // Zusätzliche Notification für andere Views
                            NotificationCenter.default.post(name: .reloadLocationsAndToilets, object: nil)
                            
                            // Kurze Verzögerung, damit die UI aktualisiert werden kann
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                                self.presentationMode.wrappedValue.dismiss()
                            }
                        }
                    }
                    
                case .failure(let joinError):
                    print("[ERROR] JoinLocationView: Join fehlgeschlagen: \(joinError.localizedDescription)")
                    
                    // Spezifische Fehlerbehandlung basierend auf JoinError-Enum
                    switch joinError {
                    case .inviteNotFound:
                        self.errorMessage = "Kein passender Einladungs-Code gefunden. Bitte prüfen Sie den Code oder fragen Sie den Besitzer nach einem neuen Code."
                    case .inviteExpired:
                        self.errorMessage = "Die Einladung ist abgelaufen. Bitte fragen Sie den Besitzer nach einem neuen Einladungscode."
                    case .malformedShareURL:
                        self.errorMessage = "Die Einladung ist beschädigt. Bitte fragen Sie den Besitzer nach einem neuen Einladungscode."
                    case .fetchShareMetadata(let ckError):
                        self.errorMessage = "Netzwerkfehler beim Laden der Einladung. Bitte versuchen Sie es erneut."
                        print("[ERROR] FetchShareMetadata Fehler: \(ckError.localizedDescription)")
                    case .acceptShare(let ckError):
                        self.errorMessage = "Fehler beim Beitritt. Möglicherweise sind Sie bereits Mitglied oder die Einladung ist ungültig."
                        print("[ERROR] AcceptShare Fehler: \(ckError.localizedDescription)")
                    case .insufficientMetadata:
                        self.errorMessage = "Nicht genügend Metadaten verfügbar, um dem Standort beizutreten. Bitte fragen Sie den Besitzer nach einem neuen Einladungscode."
                    case .shareNotAvailable:
                        self.errorMessage = "Der geteilte Standort ist nicht mehr verfügbar. Bitte fragen Sie den Besitzer nach einem neuen Einladungscode."
                    case .networkError:
                        self.errorMessage = "Netzwerkfehler beim Beitritt. Bitte überprüfen Sie Ihre Internetverbindung und versuchen Sie es erneut."
                    case .unknown(let message):
                        self.errorMessage = "Unbekannter Fehler: \(message)"
                    }
                    
                    self.showError = true
                }
            }
        }
    }
    
    private func cacheJoinedLocation(_ location: LocationProfile) {
        do {
            // Lade bestehende gecachte Locations
            var cachedLocations: [LocationProfile] = []
            if let cachedData = UserDefaults.standard.data(forKey: "cachedJoinedLocations"),
               let decoded = try? JSONDecoder().decode([LocationProfile].self, from: cachedData) {
                cachedLocations = decoded
            }
            
            // Füge die neue Location hinzu (falls nicht bereits vorhanden)
            if !cachedLocations.contains(where: { $0.id == location.id }) {
                cachedLocations.append(location)
                
                // Speichere den aktualisierten Cache
                let encodedData = try JSONEncoder().encode(cachedLocations)
                UserDefaults.standard.set(encodedData, forKey: "cachedJoinedLocations")
                print("[DEBUG] JoinLocationView: Beigetretene Location gecacht: \(location.name)")
            }
        } catch {
            print("[ERROR] JoinLocationView: Fehler beim Cachen der Location: \(error)")
        }
    }
}

#Preview {
    JoinLocationView(mainViewModel: MainViewModel())
}