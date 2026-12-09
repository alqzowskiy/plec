use thiserror::Error;

pub const PROTOCOL_VERSION: u64 = 1;

const TYPE_HELLO: u64 = 0;
const TYPE_WELCOME: u64 = 1;
const TYPE_UPDATES: u64 = 2;
const TYPE_PUSH: u64 = 3;
const TYPE_ACK: u64 = 4;
const TYPE_STATE_REQUEST: u64 = 5;
const TYPE_STATE: u64 = 6;
const TYPE_AWARENESS: u64 = 7;
const TYPE_ERROR: u64 = 8;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RemoteUpdate {
    pub seq: u64,
    pub doc_id: String,
    pub author_user_id: String,
    pub update: Vec<u8>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Message {
    Hello {
        last_seq: u64,
        client_id: String,
        protocol: u64,
    },
    Welcome {
        head_seq: u64,
        compacted_before: u64,
    },
    Updates(Vec<RemoteUpdate>),
    Push {
        request_id: u64,
        doc_id: String,
        update: Vec<u8>,
    },
    Ack {
        request_id: u64,
        seq: u64,
    },
    StateRequest {
        doc_id: String,
        state_vector: Vec<u8>,
    },
    State {
        doc_id: String,
        seq: u64,
        update: Vec<u8>,
    },
    Awareness {
        client_id: String,
        payload: Vec<u8>,
    },
    Error {
        code: u64,
        message: String,
    },
}

#[derive(Debug, Error, Clone, PartialEq, Eq)]
pub enum ProtocolError {
    #[error("the message is truncated")]
    Truncated,
    #[error("unknown message type {0}")]
    UnknownType(u64),
    #[error("a string is not valid UTF-8")]
    InvalidUtf8,
    #[error("trailing bytes after the message")]
    TrailingBytes,
    #[error("a number does not fit in 64 bits")]
    VarintOverflow,
}

#[derive(Default)]
pub(crate) struct Writer {
    bytes: Vec<u8>,
}

impl Writer {
    pub fn varint(&mut self, mut value: u64) {
        while value >= 0x80 {
            self.bytes.push((value as u8 & 0x7f) | 0x80);
            value >>= 7;
        }
        self.bytes.push(value as u8);
    }

    pub fn bytes(&mut self, bytes: &[u8]) {
        self.varint(bytes.len() as u64);
        self.bytes.extend_from_slice(bytes);
    }

    pub fn string(&mut self, text: &str) {
        self.bytes(text.as_bytes());
    }

    pub fn finish(self) -> Vec<u8> {
        self.bytes
    }
}

pub(crate) struct Reader<'a> {
    bytes: &'a [u8],
    position: usize,
}

impl<'a> Reader<'a> {
    pub fn new(bytes: &'a [u8]) -> Self {
        Self { bytes, position: 0 }
    }

    pub fn is_empty(&self) -> bool {
        self.position >= self.bytes.len()
    }

    pub fn position(&self) -> usize {
        self.position
    }

    pub fn varint(&mut self) -> Result<u64, ProtocolError> {
        let mut value: u64 = 0;
        let mut shift = 0u32;
        loop {
            let byte = *self
                .bytes
                .get(self.position)
                .ok_or(ProtocolError::Truncated)?;
            self.position += 1;
            let low = u64::from(byte & 0x7f);
            if shift == 63 && low > 1 {
                return Err(ProtocolError::VarintOverflow);
            }
            value |= low << shift;
            if byte & 0x80 == 0 {
                return Ok(value);
            }
            shift += 7;
            if shift > 63 {
                return Err(ProtocolError::VarintOverflow);
            }
        }
    }

    pub fn bytes(&mut self) -> Result<&'a [u8], ProtocolError> {
        let length = usize::try_from(self.varint()?).map_err(|_| ProtocolError::Truncated)?;
        let end = self
            .position
            .checked_add(length)
            .filter(|end| *end <= self.bytes.len())
            .ok_or(ProtocolError::Truncated)?;
        let slice = &self.bytes[self.position..end];
        self.position = end;
        Ok(slice)
    }

    pub fn string(&mut self) -> Result<String, ProtocolError> {
        let bytes = self.bytes()?;
        String::from_utf8(bytes.to_vec()).map_err(|_| ProtocolError::InvalidUtf8)
    }
}

pub fn encode(message: &Message) -> Vec<u8> {
    let mut writer = Writer::default();
    match message {
        Message::Hello {
            last_seq,
            client_id,
            protocol,
        } => {
            writer.varint(TYPE_HELLO);
            writer.varint(*last_seq);
            writer.string(client_id);
            writer.varint(*protocol);
        }
        Message::Welcome {
            head_seq,
            compacted_before,
        } => {
            writer.varint(TYPE_WELCOME);
            writer.varint(*head_seq);
            writer.varint(*compacted_before);
        }
        Message::Updates(updates) => {
            writer.varint(TYPE_UPDATES);
            writer.varint(updates.len() as u64);
            for update in updates {
                writer.varint(update.seq);
                writer.string(&update.doc_id);
                writer.string(&update.author_user_id);
                writer.bytes(&update.update);
            }
        }
        Message::Push {
            request_id,
            doc_id,
            update,
        } => {
            writer.varint(TYPE_PUSH);
            writer.varint(*request_id);
            writer.string(doc_id);
            writer.bytes(update);
        }
        Message::Ack { request_id, seq } => {
            writer.varint(TYPE_ACK);
            writer.varint(*request_id);
            writer.varint(*seq);
        }
        Message::StateRequest {
            doc_id,
            state_vector,
        } => {
            writer.varint(TYPE_STATE_REQUEST);
            writer.string(doc_id);
            writer.bytes(state_vector);
        }
        Message::State {
            doc_id,
            seq,
            update,
        } => {
            writer.varint(TYPE_STATE);
            writer.string(doc_id);
            writer.varint(*seq);
            writer.bytes(update);
        }
        Message::Awareness { client_id, payload } => {
            writer.varint(TYPE_AWARENESS);
            writer.string(client_id);
            writer.bytes(payload);
        }
        Message::Error { code, message } => {
            writer.varint(TYPE_ERROR);
            writer.varint(*code);
            writer.string(message);
        }
    }
    writer.finish()
}

pub fn decode(bytes: &[u8]) -> Result<Message, ProtocolError> {
    let mut reader = Reader::new(bytes);
    let message = match reader.varint()? {
        TYPE_HELLO => Message::Hello {
            last_seq: reader.varint()?,
            client_id: reader.string()?,
            protocol: reader.varint()?,
        },
        TYPE_WELCOME => Message::Welcome {
            head_seq: reader.varint()?,
            compacted_before: reader.varint()?,
        },
        TYPE_UPDATES => {
            let count = reader.varint()?;
            let mut updates = Vec::new();
            for _ in 0..count {
                updates.push(RemoteUpdate {
                    seq: reader.varint()?,
                    doc_id: reader.string()?,
                    author_user_id: reader.string()?,
                    update: reader.bytes()?.to_vec(),
                });
            }
            Message::Updates(updates)
        }
        TYPE_PUSH => Message::Push {
            request_id: reader.varint()?,
            doc_id: reader.string()?,
            update: reader.bytes()?.to_vec(),
        },
        TYPE_ACK => Message::Ack {
            request_id: reader.varint()?,
            seq: reader.varint()?,
        },
        TYPE_STATE_REQUEST => Message::StateRequest {
            doc_id: reader.string()?,
            state_vector: reader.bytes()?.to_vec(),
        },
        TYPE_STATE => Message::State {
            doc_id: reader.string()?,
            seq: reader.varint()?,
            update: reader.bytes()?.to_vec(),
        },
        TYPE_AWARENESS => Message::Awareness {
            client_id: reader.string()?,
            payload: reader.bytes()?.to_vec(),
        },
        TYPE_ERROR => Message::Error {
            code: reader.varint()?,
            message: reader.string()?,
        },
        other => return Err(ProtocolError::UnknownType(other)),
    };
    if reader.is_empty() {
        Ok(message)
    } else {
        Err(ProtocolError::TrailingBytes)
    }
}
