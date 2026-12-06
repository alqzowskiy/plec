use time::OffsetDateTime;
use time::format_description::well_known::Rfc3339;

const EPOCH_TIMESTAMP: &str = "1970-01-01T00:00:00Z";
const NANOSECONDS_PER_SECOND: i64 = 1_000_000_000;

pub fn now_timestamp() -> String {
    format_timestamp(OffsetDateTime::now_utc())
}

pub fn timestamp_from_unix_nanoseconds(nanoseconds: i64) -> String {
    OffsetDateTime::from_unix_timestamp(nanoseconds.div_euclid(NANOSECONDS_PER_SECOND))
        .map_or_else(|_| EPOCH_TIMESTAMP.to_owned(), format_timestamp)
}

fn format_timestamp(moment: OffsetDateTime) -> String {
    moment
        .replace_nanosecond(0)
        .unwrap_or(moment)
        .format(&Rfc3339)
        .unwrap_or_else(|_| EPOCH_TIMESTAMP.to_owned())
}

#[cfg(test)]
mod tests {
    use super::{now_timestamp, timestamp_from_unix_nanoseconds};

    #[test]
    fn file_times_convert_to_timestamps() {
        assert_eq!(
            timestamp_from_unix_nanoseconds(1_700_000_000_123_456_789),
            "2023-11-14T22:13:20Z"
        );
        assert_eq!(timestamp_from_unix_nanoseconds(0), "1970-01-01T00:00:00Z");
    }

    #[test]
    fn timestamp_is_utc_with_second_precision() {
        let timestamp = now_timestamp();
        assert_eq!(timestamp.len(), 20);
        assert!(timestamp.ends_with('Z'));
        assert_eq!(&timestamp[10..11], "T");
    }
}
