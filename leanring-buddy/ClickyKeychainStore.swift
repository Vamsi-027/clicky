//
//  ClickyKeychainStore.swift
//  leanring-buddy
//
//  Small wrapper around the macOS Keychain for secrets the user gives
//  Clicky: pasted API keys and the ChatGPT sign-in tokens. These never go in
//  UserDefaults or Info.plist, which are plain files anyone can read.
//

import Foundation
import Security

enum ClickyKeychainStore {
    /// All Clicky secrets live under one service name so they are easy to
    /// find (and delete) in Keychain Access.
    private static let keychainServiceName = "com.clicky.secrets"

    /// Saves `secretValue` under `accountName`, replacing any earlier value.
    @discardableResult
    static func saveSecret(_ secretValue: String, forAccountName accountName: String) -> Bool {
        guard let secretData = secretValue.data(using: .utf8) else { return false }

        let itemQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainServiceName,
            kSecAttrAccount as String: accountName
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: secretData
        ]

        let updateStatus = SecItemUpdate(itemQuery as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }

        guard updateStatus == errSecItemNotFound else {
            print("⚠️ Keychain update failed for \(accountName): \(updateStatus)")
            return false
        }

        var newItemAttributes = itemQuery
        newItemAttributes[kSecValueData as String] = secretData
        // Only readable while the Mac is unlocked, and never synced to other
        // devices through iCloud Keychain.
        newItemAttributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let addStatus = SecItemAdd(newItemAttributes as CFDictionary, nil)
        if addStatus != errSecSuccess {
            print("⚠️ Keychain add failed for \(accountName): \(addStatus)")
        }
        return addStatus == errSecSuccess
    }

    /// Returns the secret saved under `accountName`, or nil if there is none.
    static func readSecret(forAccountName accountName: String) -> String? {
        let readQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainServiceName,
            kSecAttrAccount as String: accountName,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var readResult: CFTypeRef?
        let readStatus = SecItemCopyMatching(readQuery as CFDictionary, &readResult)
        guard readStatus == errSecSuccess,
              let secretData = readResult as? Data,
              let secretValue = String(data: secretData, encoding: .utf8) else {
            return nil
        }
        return secretValue
    }

    /// Deletes the secret saved under `accountName`, if any.
    static func deleteSecret(forAccountName accountName: String) {
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainServiceName,
            kSecAttrAccount as String: accountName
        ]
        SecItemDelete(deleteQuery as CFDictionary)
    }
}
