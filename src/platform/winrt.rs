use std::{ffi::c_void, sync::OnceLock};
use windows::{
    core::{w, Error, Interface, Result, RuntimeName, HRESULT, HSTRING},
    Win32::{
        Foundation::{CO_E_NOTINITIALIZED, E_NOTIMPL, E_POINTER},
        System::WinRT::{IActivationFactory, RoGetActivationFactory},
    },
};
use winapi::um::libloaderapi::{GetModuleHandleW, GetProcAddress};

pub type CreateMethod =
    unsafe extern "system" fn(*mut c_void, *mut c_void, *mut *mut c_void) -> HRESULT;

pub fn factory<C: RuntimeName, I: Interface>() -> Result<I> {
    if !has_winrt() {
        return Err(Error::from_hresult(E_NOTIMPL));
    }
    let name = HSTRING::from(C::NAME);
    match unsafe { RoGetActivationFactory(&name) } {
        Err(e) if e.code() == CO_E_NOTINITIALIZED && join_mta() => unsafe {
            RoGetActivationFactory(&name)
        },
        found => found,
    }
}

pub fn activate<C: RuntimeName + Interface>() -> Result<C> {
    unsafe { factory::<C, IActivationFactory>()?.ActivateInstance() }?.cast()
}

pub unsafe fn create<T: Interface>(
    factory: &impl Interface,
    method: CreateMethod,
    arg: *mut c_void,
) -> Result<T> {
    let mut created = std::ptr::null_mut();
    method(factory.as_raw(), arg, &mut created).ok()?;
    if created.is_null() {
        return Err(Error::from_hresult(E_POINTER));
    }
    Ok(T::from_raw(created))
}

fn has_winrt() -> bool {
    static FOUND: OnceLock<bool> = OnceLock::new();
    *FOUND.get_or_init(|| hbb_common::platform::windows::is_windows_version_or_greater(6, 2, 0, 0, 0))
}

fn join_mta() -> bool {
    static JOINED: OnceLock<bool> = OnceLock::new();
    *JOINED.get_or_init(|| unsafe {
        let ole32 = GetModuleHandleW(w!("ole32.dll").as_ptr());
        if ole32.is_null() {
            return false;
        }
        let increment = GetProcAddress(ole32, b"CoIncrementMTAUsage\0".as_ptr() as _);
        if increment.is_null() {
            return false;
        }
        let increment: unsafe extern "system" fn(*mut *mut c_void) -> HRESULT =
            std::mem::transmute(increment);
        let mut cookie = std::ptr::null_mut();
        increment(&mut cookie).is_ok()
    })
}
