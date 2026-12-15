import StoreKit
import os

@MainActor
class TipJarManager: ObservableObject {
    static let shared = TipJarManager()

    @Published var products: [Product] = []
    @Published var isLoading = false
    @Published var purchaseState: PurchaseState = .ready

    enum PurchaseState: Equatable {
        case ready
        case purchasing
        case purchased
        case failed(String)
    }

    private let productIDs: Set<String> = [
        "pl.falami.studio.QuickMD.tip.small",
        "pl.falami.studio.QuickMD.tip.medium",
        "pl.falami.studio.QuickMD.tip.large"
    ]

    private let logger = Logger(subsystem: "pl.falami.studio.QuickMD", category: "TipJar")
    private var transactionListener: Task<Void, Never>?

    private init() {
        transactionListener = listenForTransactions()
    }

    deinit {
        transactionListener?.cancel()
    }

    private func listenForTransactions() -> Task<Void, Never> {
        Task.detached { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result {
                    await transaction.finish()
                    // Re-capture weakly: referencing the outer weak `self` var
                    // directly inside this Sendable closure is rejected by
                    // older toolchains (CI runner).
                    await MainActor.run { [weak self] in
                        self?.purchaseState = .purchased
                    }
                }
            }
        }
    }

    func loadProducts() async {
        isLoading = true

        do {
            let storeProducts = try await Product.products(for: productIDs)
            products = storeProducts.sorted { $0.price < $1.price }
        } catch {
            logger.error("Failed to load products: \(error.localizedDescription)")
            products = []
        }

        isLoading = false
    }

    func purchase(_ product: Product) async {
        purchaseState = .purchasing

        do {
            let result = try await product.purchase()

            switch result {
            case .success(let verification):
                switch verification {
                case .verified(let transaction):
                    await transaction.finish()
                    purchaseState = .purchased
                case .unverified(_, let error):
                    purchaseState = .failed(Self.verificationFailed(error.localizedDescription))
                }
            case .userCancelled:
                purchaseState = .ready
            case .pending:
                purchaseState = .ready
            @unknown default:
                purchaseState = .ready
            }
        } catch {
            purchaseState = .failed(error.localizedDescription)
        }
    }

    func resetPurchaseState() {
        purchaseState = .ready
    }

    /// The Tip Jar's line when the App Store could not verify a purchase;
    /// `reason` is the system's own text.
    nonisolated static func verificationFailed(_ reason: String) -> String {
        L10n.tr("Verification failed: \(reason)")
    }
}

extension Product {
    var emoji: String {
        switch id {
        case "pl.falami.studio.QuickMD.tip.small":
            return "☕"
        case "pl.falami.studio.QuickMD.tip.medium":
            return "🍕"
        case "pl.falami.studio.QuickMD.tip.large":
            return "🎉"
        default:
            return "💝"
        }
    }

    var tipName: String {
        switch id {
        case "pl.falami.studio.QuickMD.tip.small":
            return L10n.tr("Small Tip")
        case "pl.falami.studio.QuickMD.tip.medium":
            return L10n.tr("Medium Tip")
        case "pl.falami.studio.QuickMD.tip.large":
            return L10n.tr("Large Tip")
        default:
            return displayName
        }
    }
}
