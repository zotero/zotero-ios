//
//  NavigationViewController.swift
//  Zotero
//
//  Created by Michal Rentka on 08.12.2020.
//  Copyright © 2020 Corporation for Digital Scholarship. All rights reserved.
//

import UIKit

protocol NavigationBarLayoutObserver: UIViewController {
    func navigationBarDidLayout()
}

class NavigationViewController: UINavigationController {
    var dismissHandler: (() -> Void)?
    var statusBarVisible: Bool = true

    override var prefersStatusBarHidden: Bool {
        return !statusBarVisible
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        (topViewController as? NavigationBarLayoutObserver)?.navigationBarDidLayout()
    }

    deinit {
        dismissHandler?()
    }
}
