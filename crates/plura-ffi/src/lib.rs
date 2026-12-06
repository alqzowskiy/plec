pub fn core_version() -> String {
    plura_core::version().to_owned()
}

#[cfg(test)]
mod tests {
    use super::core_version;

    #[test]
    fn core_version_matches_core() {
        assert_eq!(core_version(), plura_core::version());
    }
}
