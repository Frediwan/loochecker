import SwiftUI

struct LocationNameOverlayView: View {
    @Binding var name: String
    @Binding var isPresented: Bool
    let onSave: (String) -> Void
    let existingNames: [String] // Für Duplikat-Prüfung
    
    @State private var tempName: String = ""
    @State private var showError = false
    @State private var errorMessage = ""
    
    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("Standortname", text: $tempName)
                        .autocapitalization(.words)
                        .disableAutocorrection(true)
                        .onChange(of: tempName) {
                            validateInput()
                        }
                    
                    if !tempName.isEmpty && !isValidInput {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                }
                
                Section {
                    Text("Der Standortname wird für alle Mitglieder sichtbar sein.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Standort bearbeiten")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") {
                        isPresented = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Speichern") {
                        saveLocationName()
                    }
                    .disabled(!isValidInput || tempName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .alert("Fehler", isPresented: $showError) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(errorMessage)
            }
            .onAppear {
                tempName = name
            }
        }
    }
    
    private var isValidInput: Bool {
        let trimmedName = tempName.trimmingCharacters(in: .whitespaces)
        
        if trimmedName.isEmpty {
            errorMessage = "Der Standortname darf nicht leer sein."
            return false
        }
        
        if trimmedName.count < 2 {
            errorMessage = "Der Standortname muss mindestens 2 Zeichen lang sein."
            return false
        }
        
        if trimmedName.count > 50 {
            errorMessage = "Der Standortname darf maximal 50 Zeichen lang sein."
            return false
        }
        
        // Prüfe auf Duplikate (case-insensitive)
        let trimmedLower = trimmedName.lowercased()
        if existingNames.contains(where: { $0.lowercased() == trimmedLower }) {
            errorMessage = "Ein Standort mit diesem Namen existiert bereits."
            return false
        }
        
        return true
    }
    
    private func validateInput() {
        _ = isValidInput
    }
    
    private func saveLocationName() {
        let trimmedName = tempName.trimmingCharacters(in: .whitespaces)
        
        guard isValidInput else {
            showError = true
            return
        }
        
        onSave(trimmedName)
        isPresented = false
    }
}

#Preview {
    LocationNameOverlayView(
        name: .constant("Test Location"),
        isPresented: .constant(true),
        onSave: { _ in },
        existingNames: ["Andere Location", "Test Location 2"]
    )
}
