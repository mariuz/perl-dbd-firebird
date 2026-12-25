//! Firebird client implementation in pure rust

// (DBD::FirebirdRust) the vendored copy builds without the warnings that
// cargo hides for crates from the registry
#![allow(dead_code, unexpected_cfgs)]

mod arc4;
mod blr;
mod chacha;
mod client;
mod consts;
mod events;
mod raw;
mod services;
mod srp;
mod status_map;
mod util;
mod wire;
mod xsqlda;

pub use client::{
    take_status_vector, DbHandle, InfoKind, RustFbClient, RustFbClientAttachmentConfig, StmtHandle, StmtHandleData,
    SvcHandle, TrHandle,
};
pub use raw::RawValue;
pub use services::RustServiceManager;

#[cfg(feature = "fuzz_testing")]
pub use self::{blr::*, wire::*, xsqlda::*};
