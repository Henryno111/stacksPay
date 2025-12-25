# StacksPay: Complete Build Guide
## Decentralized Subscription & Billing Platform on Stacks

### Table of Contents
1. [Project Overview](#project-overview)
2. [Architecture](#architecture)
3. [Prerequisites](#prerequisites)
4. [Smart Contract Setup](#smart-contract-setup)
5. [Frontend Setup](#frontend-setup)
6. [Integration Guide](#integration-guide)
7. [Deployment](#deployment)

---

## Project Overview

**StacksPay** is a decentralized SaaS platform for managing subscriptions and billing using STX transactions on the Stacks blockchain.

### Core Features
- Recurring subscription payments in STX
- Multi-tier subscription plans
- Automated billing cycles
- Usage-based micro-transactions
- On-chain invoice records
- Revenue analytics dashboard
- Smart contract escrow for service guarantees

### Tech Stack
- **Smart Contracts**: Clarity 3.0+
- **Frontend**: React 19 with TypeScript
- **Blockchain**: Stacks
- **Wallet Integration**: WalletConnect
- **Styling**: Tailwind CSS + Framer Motion
- **State Management**: Zustand
- **Build Tool**: Vite

---

## Architecture

### Smart Contract Modules

```
contracts/
├── subscription-manager.clar      # Main subscription logic
├── payment-processor.clar         # Payment handling & routing
├── plan-registry.clar             # Subscription plan definitions
├── invoice-storage.clar           # On-chain invoice records
└── escrow-manager.clar           # Escrow for service guarantees
```

### Contract Relationships
```
subscription-manager (Core)
    ├── calls → payment-processor (for STX transfers)
    ├── reads → plan-registry (for pricing/features)
    ├── writes → invoice-storage (for records)
    └── calls → escrow-manager (for disputes)
```

---

## Prerequisites

### Required Tools
```bash
# Node.js 20+
node --version  # v20.x.x or higher

# Clarinet (Stacks development tool)
clarinet --version  # v2.0.0+

# Stacks CLI
stx --version
```

### Installation
```bash
# Install Clarinet
curl -L https://github.com/hirosystems/clarinet/releases/download/v2.9.0/clarinet-linux-x64.tar.gz | tar xz
sudo mv clarinet /usr/local/bin/

# Install Stacks CLI
npm install -g @stacks/cli

# Verify installations
clarinet --version
stx --version
```

---

## Smart Contract Setup

### Step 1: Initialize Clarinet Project

```bash
# Create project directory
mkdir stackspay
cd stackspay

# Initialize Clarinet
clarinet new .
```

### Step 2: Create Contract Structure

```bash
# Create all contract files
clarinet contract new subscription-manager
clarinet contract new payment-processor
clarinet contract new plan-registry
clarinet contract new invoice-storage
clarinet contract new escrow-manager
```

### Step 3: Implement Smart Contracts

#### **subscription-manager.clar**
```clarity
;; subscription-manager.clar
;; Core subscription management contract

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-expired (err u104))
(define-constant err-insufficient-payment (err u105))

;; Data Variables
(define-data-var platform-fee-percentage uint u250) ;; 2.5% = 250 basis points

;; Data Maps
(define-map subscriptions
    { subscriber: principal, plan-id: uint }
    {
        start-block: uint,
        end-block: uint,
        auto-renew: bool,
        status: (string-ascii 20)
    }
)

(define-map user-subscription-count
    principal
    uint
)

;; Public Functions

;; Subscribe to a plan
(define-public (subscribe (plan-id uint) (duration-blocks uint))
    (let (
        (plan-details (unwrap! (contract-call? .plan-registry get-plan plan-id) err-not-found))
        (price-per-block (get price-per-block plan-details))
        (total-cost (* price-per-block duration-blocks))
        (current-block-height block-height)
        (end-block (+ current-block-height duration-blocks))
    )
        ;; Process payment
        (try! (contract-call? .payment-processor process-subscription-payment 
            tx-sender 
            total-cost 
            plan-id))
        
        ;; Create subscription record
        (map-set subscriptions
            { subscriber: tx-sender, plan-id: plan-id }
            {
                start-block: current-block-height,
                end-block: end-block,
                auto-renew: true,
                status: "active"
            }
        )
        
        ;; Update subscription count
        (map-set user-subscription-count
            tx-sender
            (+ (default-to u0 (map-get? user-subscription-count tx-sender)) u1)
        )
        
        ;; Create invoice
        (try! (contract-call? .invoice-storage create-invoice
            tx-sender
            plan-id
            total-cost
            current-block-height
            end-block
        ))
        
        (ok true)
    )
)

;; Renew subscription
(define-public (renew-subscription (plan-id uint) (duration-blocks uint))
    (let (
        (subscription (unwrap! (map-get? subscriptions { subscriber: tx-sender, plan-id: plan-id }) err-not-found))
        (plan-details (unwrap! (contract-call? .plan-registry get-plan plan-id) err-not-found))
        (price-per-block (get price-per-block plan-details))
        (total-cost (* price-per-block duration-blocks))
        (current-end-block (get end-block subscription))
        (new-end-block (+ current-end-block duration-blocks))
    )
        ;; Process payment
        (try! (contract-call? .payment-processor process-subscription-payment 
            tx-sender 
            total-cost 
            plan-id))
        
        ;; Update subscription
        (map-set subscriptions
            { subscriber: tx-sender, plan-id: plan-id }
            (merge subscription { end-block: new-end-block })
        )
        
        ;; Create renewal invoice
        (try! (contract-call? .invoice-storage create-invoice
            tx-sender
            plan-id
            total-cost
            block-height
            new-end-block
        ))
        
        (ok true)
    )
)

;; Cancel subscription
(define-public (cancel-subscription (plan-id uint))
    (let (
        (subscription (unwrap! (map-get? subscriptions { subscriber: tx-sender, plan-id: plan-id }) err-not-found))
    )
        (map-set subscriptions
            { subscriber: tx-sender, plan-id: plan-id }
            (merge subscription { 
                auto-renew: false,
                status: "cancelled"
            })
        )
        (ok true)
    )
)

;; Check if subscription is active
(define-read-only (is-subscription-active (subscriber principal) (plan-id uint))
    (match (map-get? subscriptions { subscriber: subscriber, plan-id: plan-id })
        subscription (and 
            (is-eq (get status subscription) "active")
            (>= (get end-block subscription) block-height)
        )
        false
    )
)

;; Get subscription details
(define-read-only (get-subscription (subscriber principal) (plan-id uint))
    (ok (map-get? subscriptions { subscriber: subscriber, plan-id: plan-id }))
)
```

#### **payment-processor.clar**
```clarity
;; payment-processor.clar
;; Handles all payment processing and STX transfers

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u200))
(define-constant err-transfer-failed (err u201))
(define-constant err-insufficient-balance (err u202))

;; Data Variables
(define-data-var treasury-address principal contract-owner)
(define-data-var platform-fee-bps uint u250) ;; 2.5%

;; Process subscription payment
(define-public (process-subscription-payment (payer principal) (amount uint) (plan-id uint))
    (let (
        (fee-amount (/ (* amount (var-get platform-fee-bps)) u10000))
        (merchant-amount (- amount fee-amount))
    )
        ;; Transfer platform fee to treasury
        (try! (stx-transfer? fee-amount payer (var-get treasury-address)))
        
        ;; Transfer remaining to merchant (contract itself acts as escrow)
        (try! (stx-transfer? merchant-amount payer (as-contract tx-sender)))
        
        (ok { total: amount, fee: fee-amount, merchant: merchant-amount })
    )
)

;; Process usage-based payment
(define-public (process-usage-payment (payer principal) (amount uint) (usage-units uint))
    (let (
        (fee-amount (/ (* amount (var-get platform-fee-bps)) u10000))
        (merchant-amount (- amount fee-amount))
    )
        (try! (stx-transfer? fee-amount payer (var-get treasury-address)))
        (try! (stx-transfer? merchant-amount payer (as-contract tx-sender)))
        
        (ok { total: amount, fee: fee-amount, merchant: merchant-amount, units: usage-units })
    )
)

;; Withdraw funds (merchant)
(define-public (withdraw-funds (amount uint) (recipient principal))
    (begin
        ;; Only contract owner can withdraw
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        
        ;; Transfer from contract to recipient
        (try! (as-contract (stx-transfer? amount tx-sender recipient)))
        
        (ok amount)
    )
)

;; Admin functions
(define-public (set-treasury-address (new-address principal))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        (var-set treasury-address new-address)
        (ok true)
    )
)

(define-public (set-platform-fee (new-fee-bps uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        (asserts! (<= new-fee-bps u1000) err-unauthorized) ;; Max 10%
        (var-set platform-fee-bps new-fee-bps)
        (ok true)
    )
)

;; Read-only functions
(define-read-only (get-treasury-address)
    (ok (var-get treasury-address))
)

(define-read-only (get-platform-fee)
    (ok (var-get platform-fee-bps))
)
```

#### **plan-registry.clar**
```clarity
;; plan-registry.clar
;; Manages subscription plan definitions

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u300))
(define-constant err-not-found (err u301))
(define-constant err-already-exists (err u302))

;; Data Maps
(define-map plans
    uint  ;; plan-id
    {
        name: (string-ascii 50),
        description: (string-ascii 200),
        price-per-block: uint,
        features: (list 10 (string-ascii 50)),
        active: bool,
        created-at: uint
    }
)

(define-data-var next-plan-id uint u1)

;; Create new plan
(define-public (create-plan 
    (name (string-ascii 50))
    (description (string-ascii 200))
    (price-per-block uint)
    (features (list 10 (string-ascii 50)))
)
    (let (
        (plan-id (var-get next-plan-id))
    )
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        
        (map-set plans
            plan-id
            {
                name: name,
                description: description,
                price-per-block: price-per-block,
                features: features,
                active: true,
                created-at: block-height
            }
        )
        
        (var-set next-plan-id (+ plan-id u1))
        (ok plan-id)
    )
)

;; Update plan
(define-public (update-plan
    (plan-id uint)
    (name (string-ascii 50))
    (description (string-ascii 200))
    (price-per-block uint)
    (features (list 10 (string-ascii 50)))
)
    (let (
        (existing-plan (unwrap! (map-get? plans plan-id) err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        
        (map-set plans
            plan-id
            (merge existing-plan {
                name: name,
                description: description,
                price-per-block: price-per-block,
                features: features
            })
        )
        (ok true)
    )
)

;; Deactivate plan
(define-public (deactivate-plan (plan-id uint))
    (let (
        (existing-plan (unwrap! (map-get? plans plan-id) err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        (map-set plans plan-id (merge existing-plan { active: false }))
        (ok true)
    )
)

;; Read-only functions
(define-read-only (get-plan (plan-id uint))
    (ok (map-get? plans plan-id))
)

(define-read-only (get-next-plan-id)
    (ok (var-get next-plan-id))
)
```

#### **invoice-storage.clar**
```clarity
;; invoice-storage.clar
;; Stores invoice records on-chain

(define-constant err-unauthorized (err u400))

(define-map invoices
    uint  ;; invoice-id
    {
        subscriber: principal,
        plan-id: uint,
        amount: uint,
        created-at: uint,
        period-start: uint,
        period-end: uint,
        status: (string-ascii 20)
    }
)

(define-data-var next-invoice-id uint u1)

(define-public (create-invoice
    (subscriber principal)
    (plan-id uint)
    (amount uint)
    (period-start uint)
    (period-end uint)
)
    (let (
        (invoice-id (var-get next-invoice-id))
    )
        (map-set invoices
            invoice-id
            {
                subscriber: subscriber,
                plan-id: plan-id,
                amount: amount,
                created-at: block-height,
                period-start: period-start,
                period-end: period-end,
                status: "paid"
            }
        )
        
        (var-set next-invoice-id (+ invoice-id u1))
        (ok invoice-id)
    )
)

(define-read-only (get-invoice (invoice-id uint))
    (ok (map-get? invoices invoice-id))
)
```

#### **escrow-manager.clar**
```clarity
;; escrow-manager.clar
;; Manages escrow for service guarantees

(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u500))
(define-constant err-not-found (err u501))
(define-constant err-already-released (err u502))

(define-map escrows
    uint  ;; escrow-id
    {
        payer: principal,
        payee: principal,
        amount: uint,
        released: bool,
        created-at: uint,
        release-block: uint
    }
)

(define-data-var next-escrow-id uint u1)

(define-public (create-escrow
    (payee principal)
    (amount uint)
    (lock-duration uint)
)
    (let (
        (escrow-id (var-get next-escrow-id))
    )
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        
        (map-set escrows
            escrow-id
            {
                payer: tx-sender,
                payee: payee,
                amount: amount,
                released: false,
                created-at: block-height,
                release-block: (+ block-height lock-duration)
            }
        )
        
        (var-set next-escrow-id (+ escrow-id u1))
        (ok escrow-id)
    )
)

(define-public (release-escrow (escrow-id uint))
    (let (
        (escrow (unwrap! (map-get? escrows escrow-id) err-not-found))
    )
        (asserts! (not (get released escrow)) err-already-released)
        (asserts! (>= block-height (get release-block escrow)) err-unauthorized)
        
        (try! (as-contract (stx-transfer? (get amount escrow) tx-sender (get payee escrow))))
        
        (map-set escrows escrow-id (merge escrow { released: true }))
        (ok true)
    )
)

(define-read-only (get-escrow (escrow-id uint))
    (ok (map-get? escrows escrow-id))
)
```

### Step 4: Configure Clarinet.toml

```toml
[project]
name = "stackspay"
description = "Decentralized subscription billing platform"
authors = ["Your Team"]
telemetry = false
cache_dir = "./.cache"
requirements = []

[contracts.subscription-manager]
path = "contracts/subscription-manager.clar"
clarity_version = 3
epoch = 3.0

[contracts.payment-processor]
path = "contracts/payment-processor.clar"
clarity_version = 3
epoch = 3.0

[contracts.plan-registry]
path = "contracts/plan-registry.clar"
clarity_version = 3
epoch = 3.0

[contracts.invoice-storage]
path = "contracts/invoice-storage.clar"
clarity_version = 3
epoch = 3.0

[contracts.escrow-manager]
path = "contracts/escrow-manager.clar"
clarity_version = 3
epoch = 3.0

[repl.analysis]
passes = ["check_checker"]
```

### Step 5: Test Contracts

```bash
# Run tests
clarinet test

# Check contracts
clarinet check

# Start console
clarinet console
```

---

## Frontend Setup

### Step 1: Initialize React 19 Project

```bash
# Create React app with Vite
npm create vite@latest stackspay-frontend -- --template react-ts
cd stackspay-frontend
```

### Step 2: Install Dependencies

```bash
npm install @walletconnect/web3wallet \
  @stacks/connect \
  @stacks/transactions \
  @stacks/network \
  zustand \
  framer-motion \
  lucide-react \
  recharts
  
npm install -D tailwindcss postcss autoprefixer
npx tailwindcss init -p
```

### Step 3: Configure Tailwind

**tailwind.config.js**
```js
/** @type {import('tailwindcss').Config} */
export default {
  content: [
    "./index.html",
    "./src/**/*.{js,ts,jsx,tsx}",
  ],
  theme: {
    extend: {
      colors: {
        neon: {
          blue: '#00f0ff',
          purple: '#b000ff',
          pink: '#ff00e5',
        },
        dark: {
          900: '#0a0a0f',
          800: '#12121a',
          700: '#1a1a28',
        }
      },
      animation: {
        'glow': 'glow 2s ease-in-out infinite alternate',
        'float': 'float 3s ease-in-out infinite',
      },
      keyframes: {
        glow: {
          '0%': { boxShadow: '0 0 5px #00f0ff, 0 0 10px #00f0ff' },
          '100%': { boxShadow: '0 0 20px #00f0ff, 0 0 30px #00f0ff' },
        },
        float: {
          '0%, 100%': { transform: 'translateY(0px)' },
          '50%': { transform: 'translateY(-20px)' },
        }
      }
    },
  },
  plugins: [],
}
```

### Step 4: Project Structure

```
src/
├── components/
│   ├── subscription/
│   │   ├── SubscriptionCard.tsx
│   │   ├── PlanSelector.tsx
│   │   └── SubscriptionManager.tsx
│   ├── payment/
│   │   ├── PaymentForm.tsx
│   │   └── InvoiceList.tsx
│   ├── wallet/
│   │   └── WalletConnect.tsx
│   └── ui/
│       ├── Button.tsx
│       ├── Card.tsx
│       └── GlowEffect.tsx
├── hooks/
│   ├── useWallet.ts
│   ├── useSubscription.ts
│   └── useContract.ts
├── store/
│   └── useStore.ts
├── utils/
│   ├── stacks.ts
│   └── contracts.ts
├── types/
│   └── index.ts
├── App.tsx
└── main.tsx
```

---

## Integration Guide

### WalletConnect Integration

**src/hooks/useWallet.ts**
```typescript
import { useState, useEffect } from 'react';
import { AppConfig, UserSession, showConnect } from '@stacks/connect';
import { StacksMainnet, StacksTestnet } from '@stacks/network';

const appConfig = new AppConfig(['store_write', 'publish_data']);
const userSession = new UserSession({ appConfig });

export const useWallet = () => {
  const [isConnected, setIsConnected] = useState(false);
  const [address, setAddress] = useState<string>('');
  const [network] = useState(new StacksTestnet());

  useEffect(() => {
    if (userSession.isUserSignedIn()) {
      const userData = userSession.loadUserData();
      setIsConnected(true);
      setAddress(userData.profile.stxAddress.testnet);
    }
  }, []);

  const connect = () => {
    showConnect({
      appDetails: {
        name: 'StacksPay',
        icon: window.location.origin + '/logo.svg',
      },
      redirectTo: '/',
      onFinish: () => {
        const userData = userSession.loadUserData();
        setIsConnected(true);
        setAddress(userData.profile.stxAddress.testnet);
      },
      userSession,
    });
  };

  const disconnect = () => {
    userSession.signUserOut();
    setIsConnected(false);
    setAddress('');
  };

  return {
    isConnected,
    address,
    connect,
    disconnect,
    userSession,
    network,
  };
};
```

**src/hooks/useContract.ts**
```typescript
import { useState } from 'react';
import {
  makeContractCall,
  broadcastTransaction,
  AnchorMode,
  PostConditionMode,
  uintCV,
  principalCV,
  stringAsciiCV,
  listCV,
} from '@stacks/transactions';
import { useWallet } from './useWallet';

export const useContract = () => {
  const { network, userSession } = useWallet();
  const [loading, setLoading] = useState(false);

  const subscribe = async (planId: number, durationBlocks: number) => {
    setLoading(true);
    try {
      const txOptions = {
        contractAddress: 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM', // Replace with your deployed address
        contractName: 'subscription-manager',
        functionName: 'subscribe',
        functionArgs: [uintCV(planId), uintCV(durationBlocks)],
        senderKey: userSession.loadUserData().appPrivateKey,
        validateWithAbi: true,
        network,
        anchorMode: AnchorMode.Any,
        postConditionMode: PostConditionMode.Allow,
      };

      const transaction = await makeContractCall(txOptions);
      const result = await broadcastTransaction(transaction, network);
      
      return result;
    } catch (error) {
      console.error('Subscription error:', error);
      throw error;
    } finally {
      setLoading(false);
    }
  };

  const createPlan = async (
    name: string,
    description: string,
    pricePerBlock: number,
    features: string[]
  ) => {
    setLoading(true);
    try {
      const txOptions = {
        contractAddress: 'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM',
        contractName: 'plan-registry',
        functionName: 'create-plan',
        functionArgs: [
          stringAsciiCV(name),
          stringAsciiCV(description),
          uintCV(pricePerBlock),
          listCV(features.map(f => stringAsciiCV(f))),
        ],
        senderKey: userSession.loadUserData().appPrivateKey,
        network,
        anchorMode: AnchorMode.Any,
        postConditionMode: PostConditionMode.Allow,
      };

      const transaction = await makeContractCall(txOptions);
      const result = await broadcastTransaction(transaction, network);
      
      return result;
    } catch (error) {
      console.error('Create plan error:', error);
      throw error;
    } finally {
      setLoading(false);
    }
  };

  return {
    loading,
    subscribe,
    createPlan,
  };
};
```

### Component Examples

**src/components/wallet/WalletConnect.tsx**
```tsx
import { motion } from 'framer-motion';
import { Wallet, LogOut } from 'lucide-react';
import { useWallet } from '../../hooks/useWallet';

export const WalletConnect = () => {
  const { isConnected, address, connect, disconnect } = useWallet();

  return (
    <motion.div
      initial={{ opacity: 0, y: -20 }}
      animate={{ opacity: 1, y: 0 }}
      className="flex items-center gap-4"
    >
      {!isConnected ? (
        <motion.button
          whileHover={{ scale: 1.05 }}
          whileTap={{ scale: 0.95 }}
          onClick={connect}
          className="bg-gradient-to-r from-neon-blue to-neon-purple px-6 py-3 rounded-lg font-semibold flex items-center gap-2 hover:shadow-lg hover:shadow-neon-blue/50 transition-all"
        >
          <Wallet size={20} />
          Connect Wallet
        </motion.button>
      ) : (
        <div className="flex items-center gap-4">
          <div className="bg-dark-800 px-4 py-2 rounded-lg border border-neon-blue/30">
            <span className="text-neon-blue font-mono text-sm">
              {address.slice(0, 6)}...{address.slice(-4)}
            </span>
          </div>
          <motion.button
            whileHover={{ scale: 1.05 }}
            whileTap={{ scale: 0.95 }}
            onClick={disconnect}
            className="bg-red-500/20 hover:bg-red-500/30 px-4 py-2 rounded-lg flex items-center gap-2 border border-red-500/30"
          >
            <LogOut size={18} />
            Disconnect
          </motion.button>
        </div>
      )}
    </motion.div>
  );
};
```

**src/components/subscription/PlanSelector.tsx**
```tsx
import { motion } from 'framer-motion';
import { Check, Zap } from 'lucide-react';
import { useContract } from '../../hooks/useContract';

interface Plan {
  id: number;
  name: string;
  description: string;
  pricePerBlock: number;
  features: string[];
}

const PLANS: Plan[] = [
  {
    id: 1,
    name: 'Starter',
    description: 'Perfect for small projects',
    pricePerBlock: 100,
    features: ['5 Active Subscriptions', 'Basic Analytics', 'Email Support'],
  },
  {
    id: 2,
    name: 'Pro',
    description: 'For growing businesses',
    pricePerBlock: 250,
    features: ['50 Active Subscriptions', 'Advanced Analytics', 'Priority Support', 'Custom Webhooks'],
  },
  {
    id: 3,
    name: 'Enterprise',
    description: 'Unlimited scale',
    pricePerBlock: 500,
    features: ['Unlimited Subscriptions', 'Real-time Analytics', '24/7 Support', 'Custom Integration', 'Dedicated Manager'],
  },
];

export const PlanSelector = () => {
  const { subscribe, loading } = useContract();

  const handleSubscribe = async (planId: number) => {
    const durationBlocks = 4320; // ~30 days
    await subscribe(planId, durationBlocks);
  };

  return (
    <div className="grid grid-cols-1 md:grid-cols-3 gap-8 p-8">
      {PLANS.map((plan, index) => (
        <motion.div
          key={plan.id}
          initial={{ opacity: 0, y: 50 }}
          animate={{ opacity: 1,