import SwiftUI

struct NicknameEditView: View {
    @Binding var nickname: String
    let onSave: () -> Void
    let onCancel: () -> Void
    
    @State private var tempNickname: String = ""
    @State private var showError = false
    @State private var errorMessage = ""
    
    var body: some View {
        NavigationView {
            VStack(spacing: 20) {
                Text("Nickname bearbeiten")
                    .font(.headline)
                    .padding(.top)
                
                VStack(alignment: .leading, spacing: 8) {
                    Text("Neuer Nickname:")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    
                    TextField("Nickname eingeben", text: $tempNickname)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .padding(.horizontal)
                }
                
                Spacer()
            }
            .padding()
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarItems(
                leading: Button("Abbrechen") {
                    onCancel()
                },
                trailing: Button("Speichern") {
                    saveNickname()
                }
                .disabled(tempNickname.trimmingCharacters(in: .whitespaces).isEmpty)
            )
            .alert("Fehler", isPresented: $showError) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(errorMessage)
            }
            .onAppear {
                tempNickname = nickname
            }
        }
    }
    
    private func saveNickname() {
        let trimmedNickname = tempNickname.trimmingCharacters(in: .whitespaces)
        
        guard !trimmedNickname.isEmpty else {
            errorMessage = "Der Nickname darf nicht leer sein."
            showError = true
            return
        }
        
        nickname = trimmedNickname
        onSave()
    }
}

#Preview {
    NicknameEditView(
        nickname: .constant("TestUser"),
        onSave: {},
        onCancel: {}
    )
}
