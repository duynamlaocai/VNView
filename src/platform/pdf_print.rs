use super::winrt;
use hbb_common::{anyhow::anyhow, bail, log, ResultType};
use std::io;
use windows_future::IAsyncOperation;
use windows::{
    core::{w, Interface, GUID, HSTRING, PCWSTR},
    Data::Pdf::{IPdfDocumentStatics, PdfDocument, PdfPage, PdfPageRenderOptions},
    Graphics::Imaging::{BitmapEncoder, IBitmapEncoderStatics},
    Storage::Streams::{
        DataReader, DataWriter, IDataReaderFactory, IDataWriterFactory, IInputStream,
        IOutputStream, IRandomAccessStream, InMemoryRandomAccessStream,
    },
    Win32::{
        Graphics::{
            Gdi::{
                CreateDCW, DeleteDC, GetDeviceCaps, ResetDCW, SetBrushOrgEx, SetStretchBltMode,
                StretchDIBits, BITMAPINFO, DEVMODEW, DIB_RGB_COLORS, DMORIENT_LANDSCAPE,
                DMORIENT_PORTRAIT, DM_ORIENTATION, DM_OUT_BUFFER, HALFTONE, HDC, HORZRES,
                LOGPIXELSX, LOGPIXELSY, SRCCOPY, VERTRES,
            },
            Printing::{ClosePrinter, DocumentPropertiesW, OpenPrinterW, PRINTER_HANDLE},
        },
        Storage::Xps::{AbortDoc, EndDoc, EndPage, StartDocW, StartPage, DOCINFOW},
        System::WinRT::{RoInitialize, RoUninitialize, RO_INIT_MULTITHREADED},
    },
};

const MAX_RENDER_DPI: f64 = 300.0;
const DIPS_PER_INCH: f64 = 96.0;
const BMP_FILE_HEADER_LEN: usize = 14;

pub fn can_render_pdf() -> bool {
    hbb_common::platform::windows::is_windows_version_or_greater(6, 3, 0, 0, 0)
}

pub fn print_pdf(data: &[u8], printer: &str) -> ResultType<()> {
    let initialized = unsafe { RoInitialize(RO_INIT_MULTITHREADED) }.is_ok();
    let result = print_document(data, printer);
    if initialized {
        unsafe { RoUninitialize() };
    }
    result
}

fn print_document(data: &[u8], printer: &str) -> ResultType<()> {
    let document = load_document(data).map_err(|e| anyhow!("The PDF could not be read: {e}"))?;
    let page_count = document.PageCount()?;
    if page_count == 0 {
        bail!("The print job has no pages");
    }
    let name = HSTRING::from(printer);
    let mut devmode = PrinterSettings::load(&name);
    let mut landscape = is_landscape(&document.GetPage(0)?)?;
    if let Some(settings) = devmode.as_mut() {
        settings.set_landscape(landscape);
    }
    let dc = PrinterDc::open(&name, devmode.as_ref())
        .ok_or_else(|| anyhow!("Could not open the printer '{printer}': {}", io::Error::last_os_error()))?;
    let doc_name = HSTRING::from(&*hbb_common::brand::text("HopToDesk Remote Print Job"));
    let info = DOCINFOW {
        cbSize: std::mem::size_of::<DOCINFOW>() as i32,
        lpszDocName: PCWSTR(doc_name.as_ptr()),
        ..Default::default()
    };
    if unsafe { StartDocW(dc.0, &info) } <= 0 {
        bail!("The printer '{printer}' did not accept the job: {}", io::Error::last_os_error());
    }
    let printed = (|| -> ResultType<()> {
        for index in 0..page_count {
            let page = document.GetPage(index)?;
            let page_landscape = is_landscape(&page)?;
            if page_landscape != landscape {
                if let Some(settings) = devmode.as_mut() {
                    settings.set_landscape(page_landscape);
                    unsafe { ResetDCW(dc.0, settings.as_ptr()) };
                }
                landscape = page_landscape;
            }
            print_page(dc.0, &page)?;
        }
        Ok(())
    })();
    if let Err(e) = printed {
        unsafe { AbortDoc(dc.0) };
        return Err(e);
    }
    if unsafe { EndDoc(dc.0) } <= 0 {
        bail!("The printer '{printer}' did not finish the job: {}", io::Error::last_os_error());
    }
    log::info!("Printed {page_count} page(s) to '{printer}'");
    Ok(())
}

fn load_document(data: &[u8]) -> windows::core::Result<PdfDocument> {
    let stream = winrt::activate::<InMemoryRandomAccessStream>()?;
    let writer = data_writer(&stream.cast()?)?;
    writer.WriteBytes(data)?;
    writer.StoreAsync()?.get()?;
    writer.FlushAsync()?.get()?;
    writer.DetachStream()?;
    stream.Seek(0)?;
    open_pdf(&stream.cast()?)?.get()
}

fn data_writer(output: &IOutputStream) -> windows::core::Result<DataWriter> {
    let factory = winrt::factory::<DataWriter, IDataWriterFactory>()?;
    unsafe { winrt::create(&factory, factory.vtable().CreateDataWriter, output.as_raw()) }
}

fn data_reader(input: &IInputStream) -> windows::core::Result<DataReader> {
    let factory = winrt::factory::<DataReader, IDataReaderFactory>()?;
    unsafe { winrt::create(&factory, factory.vtable().CreateDataReader, input.as_raw()) }
}

fn open_pdf(stream: &IRandomAccessStream) -> windows::core::Result<IAsyncOperation<PdfDocument>> {
    let statics = winrt::factory::<PdfDocument, IPdfDocumentStatics>()?;
    unsafe { winrt::create(&statics, statics.vtable().LoadFromStreamAsync, stream.as_raw()) }
}

fn bmp_encoder_id() -> windows::core::Result<GUID> {
    let statics = winrt::factory::<BitmapEncoder, IBitmapEncoderStatics>()?;
    let mut id = GUID::zeroed();
    unsafe { (statics.vtable().BmpEncoderId)(statics.as_raw(), &mut id) }.ok()?;
    Ok(id)
}

fn is_landscape(page: &PdfPage) -> windows::core::Result<bool> {
    let size = page.Size()?;
    Ok(size.Width > size.Height)
}

fn print_page(hdc: HDC, page: &PdfPage) -> ResultType<()> {
    let size = page.Size()?;
    let page_width_in = size.Width as f64 / DIPS_PER_INCH;
    let page_height_in = size.Height as f64 / DIPS_PER_INCH;
    if page_width_in <= 0.0 || page_height_in <= 0.0 {
        bail!("A page of the print job has no size");
    }
    let (area_width, area_height, dpi_x, dpi_y) = unsafe {
        (
            GetDeviceCaps(Some(hdc), HORZRES),
            GetDeviceCaps(Some(hdc), VERTRES),
            GetDeviceCaps(Some(hdc), LOGPIXELSX),
            GetDeviceCaps(Some(hdc), LOGPIXELSY),
        )
    };
    if area_width <= 0 || area_height <= 0 || dpi_x <= 0 || dpi_y <= 0 {
        bail!("The printer did not report its page size");
    }
    let natural_width = page_width_in * dpi_x as f64;
    let natural_height = page_height_in * dpi_y as f64;
    let scale = (area_width as f64 / natural_width)
        .min(area_height as f64 / natural_height)
        .min(1.0);
    let dest_width = (natural_width * scale).round().max(1.0) as i32;
    let dest_height = (natural_height * scale).round().max(1.0) as i32;
    let dest_x = (area_width - dest_width) / 2;
    let dest_y = (area_height - dest_height) / 2;

    let render_scale = (MAX_RENDER_DPI / dpi_x.max(dpi_y) as f64).min(1.0);
    let render_width = (dest_width as f64 * render_scale).round().max(1.0) as u32;
    let render_height = (dest_height as f64 * render_scale).round().max(1.0) as u32;
    let image = PageImage::render(page, render_width, render_height)
        .map_err(|e| anyhow!("A page could not be drawn: {e}"))?;

    if unsafe { StartPage(hdc) } <= 0 {
        bail!("The printer did not start a page: {}", io::Error::last_os_error());
    }
    unsafe {
        SetStretchBltMode(hdc, HALFTONE);
        let _ = SetBrushOrgEx(hdc, 0, 0, None);
    }
    let lines = unsafe {
        StretchDIBits(
            hdc,
            dest_x,
            dest_y,
            dest_width,
            dest_height,
            0,
            0,
            image.width,
            image.height,
            Some(image.bits()),
            image.info(),
            DIB_RGB_COLORS,
            SRCCOPY,
        )
    };
    if lines <= 0 {
        let err = io::Error::last_os_error();
        unsafe { EndPage(hdc) };
        bail!("The page could not be sent to the printer: {err}");
    }
    if unsafe { EndPage(hdc) } <= 0 {
        bail!("The printer did not finish a page: {}", io::Error::last_os_error());
    }
    Ok(())
}

struct PageImage {
    body: Vec<u32>,
    bits_offset: usize,
    width: i32,
    height: i32,
}

impl PageImage {
    fn render(page: &PdfPage, width: u32, height: u32) -> ResultType<Self> {
        let options = winrt::activate::<PdfPageRenderOptions>()?;
        options.SetDestinationWidth(width)?;
        options.SetDestinationHeight(height)?;
        options.SetBitmapEncoderId(bmp_encoder_id()?)?;
        let output = winrt::activate::<InMemoryRandomAccessStream>()?;
        page.RenderWithOptionsToStreamAsync(&output, &options)?.get()?;
        let total = output.Size()?;
        if total <= BMP_FILE_HEADER_LEN as u64 || total > u32::MAX as u64 {
            bail!("unexpected image size {total}");
        }
        let reader = data_reader(&output.GetInputStreamAt(0)?)?;
        reader.LoadAsync(total as u32)?.get()?;
        let mut file_header = [0u8; BMP_FILE_HEADER_LEN];
        reader.ReadBytes(&mut file_header)?;
        let body_len = total as usize - BMP_FILE_HEADER_LEN;
        let mut body = vec![0u32; body_len.div_ceil(4)];
        reader.ReadBytes(&mut bytemuck::cast_slice_mut::<u32, u8>(&mut body)[..body_len])?;
        Self::parse(file_header, body, body_len)
    }

    fn parse(file_header: [u8; BMP_FILE_HEADER_LEN], body: Vec<u32>, body_len: usize) -> ResultType<Self> {
        if &file_header[..2] != b"BM" || body_len < 40 || body_len > body.len() * 4 {
            bail!("the page image is not a bitmap");
        }
        let bits_offset = u32::from_le_bytes(file_header[10..14].try_into()?) as usize;
        let bytes: &[u8] = bytemuck::cast_slice(&body);
        let header_len = u32::from_le_bytes(bytes[0..4].try_into()?) as usize;
        if header_len < 40
            || bits_offset < BMP_FILE_HEADER_LEN + header_len
            || bits_offset >= BMP_FILE_HEADER_LEN + body_len
        {
            bail!("the page image header is not valid");
        }
        let width = i32::from_le_bytes(bytes[4..8].try_into()?);
        let height = i32::from_le_bytes(bytes[8..12].try_into()?).unsigned_abs() as i32;
        let bit_count = u16::from_le_bytes(bytes[14..16].try_into()?) as usize;
        let compression = u32::from_le_bytes(bytes[16..20].try_into()?);
        if width <= 0 || height <= 0 || !matches!(bit_count, 24 | 32) || !matches!(compression, 0 | 3) {
            bail!("the page image format is not supported");
        }
        let stride = (width as usize * bit_count).div_ceil(32) * 4;
        let pixels_start = bits_offset - BMP_FILE_HEADER_LEN;
        if pixels_start + stride * height as usize > body_len {
            bail!("the page image is incomplete");
        }
        Ok(Self {
            body,
            bits_offset: pixels_start,
            width,
            height,
        })
    }

    fn info(&self) -> *const BITMAPINFO {
        self.body.as_ptr() as *const BITMAPINFO
    }

    fn bits(&self) -> *const std::ffi::c_void {
        let bytes: &[u8] = bytemuck::cast_slice(&self.body);
        bytes[self.bits_offset..].as_ptr() as *const std::ffi::c_void
    }
}

struct PrinterSettings(Vec<u64>);

impl PrinterSettings {
    fn load(printer: &HSTRING) -> Option<Self> {
        let mut handle = PRINTER_HANDLE::default();
        unsafe { OpenPrinterW(printer, &mut handle, None) }.ok()?;
        let size = unsafe { DocumentPropertiesW(None, handle, printer, None, None, 0) };
        let mut settings = None;
        if size >= std::mem::size_of::<DEVMODEW>() as i32 {
            let mut buffer = vec![0u64; (size as usize).div_ceil(8)];
            let filled = unsafe {
                DocumentPropertiesW(
                    None,
                    handle,
                    printer,
                    Some(buffer.as_mut_ptr() as *mut DEVMODEW),
                    None,
                    DM_OUT_BUFFER.0,
                )
            };
            if filled > 0 {
                settings = Some(Self(buffer));
            }
        }
        let _ = unsafe { ClosePrinter(handle) };
        settings
    }

    fn set_landscape(&mut self, landscape: bool) {
        let devmode = self.0.as_mut_ptr() as *mut DEVMODEW;
        unsafe {
            (*devmode).dmFields.0 |= DM_ORIENTATION.0;
            (*devmode).Anonymous1.Anonymous1.dmOrientation =
                if landscape { DMORIENT_LANDSCAPE } else { DMORIENT_PORTRAIT } as i16;
        }
    }

    fn as_ptr(&self) -> *const DEVMODEW {
        self.0.as_ptr() as *const DEVMODEW
    }
}

struct PrinterDc(HDC);

impl PrinterDc {
    fn open(printer: &HSTRING, settings: Option<&PrinterSettings>) -> Option<Self> {
        let hdc = unsafe {
            CreateDCW(
                w!("WINSPOOL"),
                printer,
                PCWSTR::null(),
                settings.map(|s| s.as_ptr()),
            )
        };
        if hdc.is_invalid() {
            None
        } else {
            Some(Self(hdc))
        }
    }
}

impl Drop for PrinterDc {
    fn drop(&mut self) {
        let _ = unsafe { DeleteDC(self.0) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bitmap(width: i32, height: i32) -> ([u8; BMP_FILE_HEADER_LEN], Vec<u32>, usize) {
        let mut header = [0u8; BMP_FILE_HEADER_LEN];
        header[..2].copy_from_slice(b"BM");
        header[10..14].copy_from_slice(&54u32.to_le_bytes());
        let pixels = (width * height.abs() * 4) as usize;
        let body_len = 40 + pixels;
        let mut body = vec![0u32; body_len.div_ceil(4)];
        let bytes: &mut [u8] = bytemuck::cast_slice_mut(&mut body);
        bytes[0..4].copy_from_slice(&40u32.to_le_bytes());
        bytes[4..8].copy_from_slice(&width.to_le_bytes());
        bytes[8..12].copy_from_slice(&height.to_le_bytes());
        bytes[14..16].copy_from_slice(&32u16.to_le_bytes());
        (header, body, body_len)
    }

    #[test]
    fn reads_a_bottom_up_and_a_top_down_bitmap() {
        let (h, b, n) = bitmap(3, 2);
        let image = PageImage::parse(h, b, n).unwrap();
        assert_eq!((image.width, image.height, image.bits_offset), (3, 2, 40));
        let (h, b, n) = bitmap(3, -2);
        assert_eq!(PageImage::parse(h, b, n).unwrap().height, 2);
    }

    #[test]
    fn refuses_a_broken_bitmap() {
        let (mut h, b, n) = bitmap(3, 2);
        h[0] = b'X';
        assert!(PageImage::parse(h, b, n).is_err());
        let (mut h, b, n) = bitmap(3, 2);
        h[10..14].copy_from_slice(&(BMP_FILE_HEADER_LEN as u32 + n as u32).to_le_bytes());
        assert!(PageImage::parse(h, b, n).is_err());
        let (h, b, n) = bitmap(0, 2);
        assert!(PageImage::parse(h, b, n).is_err());
        let (h, b, n) = bitmap(3, 2);
        assert!(PageImage::parse(h, b, n - 1).is_err());
        let (h, mut b, n) = bitmap(3, 2);
        bytemuck::cast_slice_mut::<u32, u8>(&mut b)[16..20].copy_from_slice(&4u32.to_le_bytes());
        assert!(PageImage::parse(h, b, n).is_err());
    }
}
