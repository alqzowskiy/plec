use plec_sync::protocol::{Message, PROTOCOL_VERSION, ProtocolError, RemoteUpdate, decode, encode};
use serde_json::Value;

const VECTORS: &str = include_str!("vectors/protocol.json");

fn from_hex(text: &str) -> Vec<u8> {
    assert!(
        text.len().is_multiple_of(2),
        "hex '{text}' has an odd length"
    );
    (0..text.len())
        .step_by(2)
        .map(|index| u8::from_str_radix(&text[index..index + 2], 16).expect("hex digit"))
        .collect()
}

fn number(value: &Value, key: &str) -> u64 {
    value[key]
        .as_u64()
        .unwrap_or_else(|| panic!("'{key}' is a number"))
}

fn text(value: &Value, key: &str) -> String {
    value[key]
        .as_str()
        .unwrap_or_else(|| panic!("'{key}' is a string"))
        .to_owned()
}

fn bytes(value: &Value, key: &str) -> Vec<u8> {
    from_hex(&text(value, key))
}

fn message_from(value: &Value) -> Message {
    match value["type"].as_str().expect("type") {
        "hello" => Message::Hello {
            last_seq: number(value, "last_seq"),
            client_id: text(value, "client_id"),
            protocol: number(value, "protocol"),
        },
        "welcome" => Message::Welcome {
            head_seq: number(value, "head_seq"),
            compacted_before: number(value, "compacted_before"),
        },
        "updates" => Message::Updates(
            value["updates"]
                .as_array()
                .expect("updates")
                .iter()
                .map(|update| RemoteUpdate {
                    seq: number(update, "seq"),
                    doc_id: text(update, "doc_id"),
                    author_user_id: text(update, "author_user_id"),
                    update: bytes(update, "update"),
                })
                .collect(),
        ),
        "push" => Message::Push {
            request_id: number(value, "request_id"),
            doc_id: text(value, "doc_id"),
            update: bytes(value, "update"),
        },
        "ack" => Message::Ack {
            request_id: number(value, "request_id"),
            seq: number(value, "seq"),
        },
        "state_request" => Message::StateRequest {
            doc_id: text(value, "doc_id"),
            state_vector: bytes(value, "state_vector"),
        },
        "state" => Message::State {
            doc_id: text(value, "doc_id"),
            seq: number(value, "seq"),
            update: bytes(value, "update"),
        },
        "awareness" => Message::Awareness {
            client_id: text(value, "client_id"),
            payload: bytes(value, "payload"),
        },
        "error" => Message::Error {
            code: number(value, "code"),
            message: text(value, "message"),
        },
        other => panic!("unknown vector type {other}"),
    }
}

fn vectors() -> Vec<(String, Vec<u8>, Message)> {
    let parsed: Value = serde_json::from_str(VECTORS).expect("vector file is JSON");
    parsed
        .as_array()
        .expect("vector list")
        .iter()
        .map(|vector| {
            (
                text(vector, "name"),
                bytes(vector, "hex"),
                message_from(&vector["message"]),
            )
        })
        .collect()
}

#[test]
fn every_shared_vector_encodes_and_decodes_byte_for_byte() {
    let vectors = vectors();
    assert_eq!(vectors.len(), 9);
    for (name, expected, message) in vectors {
        assert_eq!(encode(&message), expected, "encoding {name}");
        assert_eq!(decode(&expected), Ok(message), "decoding {name}");
    }
}

#[test]
fn the_protocol_version_is_one() {
    assert_eq!(PROTOCOL_VERSION, 1);
}

#[test]
fn empty_input_is_truncated() {
    assert_eq!(decode(&[]), Err(ProtocolError::Truncated));
}

#[test]
fn unknown_message_type_is_rejected() {
    assert_eq!(decode(&[9]), Err(ProtocolError::UnknownType(9)));
}

#[test]
fn trailing_bytes_are_rejected() {
    let mut hello = from_hex("000002633101");
    hello.push(0);
    assert_eq!(decode(&hello), Err(ProtocolError::TrailingBytes));
}

#[test]
fn invalid_utf8_in_a_string_is_rejected() {
    assert_eq!(decode(&[0, 0, 1, 0xff, 1]), Err(ProtocolError::InvalidUtf8));
}

#[test]
fn a_message_cut_in_the_middle_is_truncated() {
    let push = from_hex("030705737061636503010203");
    for length in 1..push.len() {
        assert_eq!(
            decode(&push[..length]),
            Err(ProtocolError::Truncated),
            "length {length}"
        );
    }
}

#[test]
fn varints_at_the_64_bit_boundary_round_trip() {
    let message = Message::Ack {
        request_id: u64::MAX,
        seq: u64::MAX - 1,
    };
    let encoded = encode(&message);
    assert_eq!(encoded.len(), 1 + 10 + 10);
    assert_eq!(decode(&encoded), Ok(message));
}

#[test]
fn a_varint_longer_than_64_bits_is_rejected() {
    let mut overlong = vec![4u8];
    overlong.extend([0xff; 9]);
    overlong.push(0x02);
    overlong.push(0);
    assert_eq!(decode(&overlong), Err(ProtocolError::VarintOverflow));
    let mut eleven_bytes = vec![4u8];
    eleven_bytes.extend([0x80; 10]);
    eleven_bytes.push(0);
    eleven_bytes.push(0);
    assert_eq!(decode(&eleven_bytes), Err(ProtocolError::VarintOverflow));
}

#[test]
fn updates_with_several_entries_round_trip() {
    let message = Message::Updates(vec![
        RemoteUpdate {
            seq: 1,
            doc_id: "space".to_owned(),
            author_user_id: "user_a".to_owned(),
            update: vec![1, 2, 3],
        },
        RemoteUpdate {
            seq: 1_000_000,
            doc_id: "b:Boards/Привет".to_owned(),
            author_user_id: "user_b".to_owned(),
            update: Vec::new(),
        },
    ]);
    assert_eq!(decode(&encode(&message)), Ok(message));
}
