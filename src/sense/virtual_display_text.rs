//! What the person sees when a virtual display cannot be added or removed. The full error stays in
//! the Host log; the session window shows the text as it comes, so it is sent in Turkish.

/// `error`: the text of the error from `virtual_display_manager::plug_in_monitor`.
pub fn plug_in_failed(error: &str) -> &'static str {
    if error.contains("install driver") {
        "Sanal ekran sürücüsü bu bilgisayara kurulamadı."
    } else if error.contains("There are already") {
        "En çok 4 sanal ekran eklenebilir."
    } else {
        "Sanal ekran eklenemedi. Birkaç saniye sonra yeniden deneyin."
    }
}

pub const PLUG_OUT_FAILED: &str = "Sanal ekran çıkarılamadı.";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reasons_are_told_apart_and_english_never_reaches_the_person() {
        let driver = plug_in_failed("Failed to install driver.");
        let full = plug_in_failed("There are already 4 monitors plugged in.");
        let other = plug_in_failed("Plugging in too frequently.");
        assert!(driver.contains("sürücüsü"));
        assert!(full.contains('4'));
        assert_ne!(driver, other);
        for text in [driver, full, other, PLUG_OUT_FAILED] {
            assert!(!text.contains("Failed"));
        }
    }
}
