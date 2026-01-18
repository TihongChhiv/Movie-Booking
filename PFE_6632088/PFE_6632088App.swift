//
//  PFE_6632088App.swift
//  PFE_6632088
//
//  Created by Jayden on 20/9/2568 BE.
//

import SwiftUI

@main
struct PFE_6632088App: App {
    @StateObject var vm = AppVM()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(vm)
        }
    }
}





