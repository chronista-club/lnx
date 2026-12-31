//! OS 境界。実機を開くのは NativeBridge::open だけで、列挙は read-only。
use crate::console::ConsoleHub;
use crate::gear::trace;
use crate::gear::{
    inventory::{self, DevicePorts, PhysicalDeviceInfo, Port},
    io_fence::{InFlight, IoFence, OutputRequest, OutputSink},
    midi_stream::MidiStream,
    runtime::{NativeBinding, Runtime},
};
use core_foundation::base::TCFType;
use core_foundation::string::CFString;
use core_foundation_sys::string::CFStringRef;
use coremidi::{
    Client, Destinations, InputPort, OutputPort, PacketBuffer, Source, VirtualDestination,
    VirtualSource,
};
use lnx_gear::midi_identify::{
    MidiCiEvent, ProbedIdentity, build_identity_request, build_midi_ci_discovery,
    build_midi_ci_get_device_info, parse_identity_reply, parse_midi_ci_event,
};
use lnx_protocol::{Lease, Phase, wire::NativePorts};
use std::{
    borrow::Cow,
    collections::{BTreeMap, BTreeSet},
    sync::{Arc, Mutex, mpsc},
    thread,
    time::{Duration, Instant},
};

type Shared = Arc<Mutex<Runtime>>;
type Finalizers = Arc<Mutex<BTreeMap<u32, Vec<u8>>>>;
type MidiSummaryCache = Arc<Mutex<BTreeMap<String, String>>>;
type ProbeCache = Arc<Mutex<BTreeMap<u32, ProbedIdentity>>>;

fn os<T>(result: Result<T, i32>) -> anyhow::Result<T> {
    result.map_err(|status| anyhow::anyhow!("CoreMIDI status {status}"))
}
fn raw_endpoint(uid: u32) -> anyhow::Result<u32> {
    let mut object = 0;
    let mut kind = 0;
    os(unsafe {
        match coremidi_sys::MIDIObjectFindByUniqueID(uid as i32, &mut object, &mut kind) {
            0 => Ok(object),
            status => Err(status),
        }
    })
}
fn midi_device_int_prop(device: u32, key: &str) -> Option<i32> {
    let cf_key = CFString::new(key);
    let mut val: i32 = 0;
    let status = unsafe {
        coremidi_sys::MIDIObjectGetIntegerProperty(
            device,
            cf_key.as_concrete_TypeRef() as CFStringRef,
            &mut val,
        )
    };
    (status == 0).then_some(val)
}

fn midi_device_str_prop(device: u32, key: &str) -> Option<String> {
    let cf_key = CFString::new(key);
    let mut raw: CFStringRef = std::ptr::null();
    let status = unsafe {
        coremidi_sys::MIDIObjectGetStringProperty(
            device,
            cf_key.as_concrete_TypeRef() as CFStringRef,
            &mut raw,
        )
    };
    if status != 0 || raw.is_null() {
        return None;
    }
    let s = unsafe { CFString::wrap_under_create_rule(raw.cast()) }.to_string();
    let trimmed = s.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

fn physical_device_with_info(uid: u32) -> Option<(u32, PhysicalDeviceInfo)> {
    let endpoint = raw_endpoint(uid).ok()?;
    let mut entity = 0;
    let mut device = 0;
    let mut id = 0;
    unsafe {
        if coremidi_sys::MIDIEndpointGetEntity(endpoint, &mut entity) != 0 || entity == 0 {
            return None;
        }
        if coremidi_sys::MIDIEntityGetDevice(entity, &mut device) != 0 || device == 0 {
            return None;
        }
        if coremidi_sys::MIDIObjectGetIntegerProperty(
            device,
            coremidi_sys::kMIDIPropertyUniqueID,
            &mut id,
        ) != 0
        {
            return None;
        }
    }
    let phys_id = id as u32;
    let vp_u32 = midi_device_int_prop(device, "USBVendorProduct")
        .map(|v| v as u32)
        .unwrap_or(0);
    let usb_vid_pid = if vp_u32 != 0 {
        Some((((vp_u32 >> 16) & 0xFFFF) as u16, (vp_u32 & 0xFFFF) as u16))
    } else {
        None
    };
    let usb_location_id = midi_device_int_prop(device, "USBLocationID")
        .map(|v| v as u32)
        .unwrap_or(0);
    let info = PhysicalDeviceInfo {
        usb_vid_pid,
        usb_location_id,
        serial_number: midi_device_str_prop(device, "SerialNumber"),
        manufacturer: midi_device_str_prop(device, "manufacturer"),
        device_model: midi_device_str_prop(device, "model"),
        device_name: midi_device_str_prop(device, "name"),
    };
    Some((phys_id, info))
}

pub fn discover() -> BTreeMap<String, DevicePorts> {
    discover_with_probes(&BTreeMap::new())
}

pub fn discover_with_probes(
    probes: &BTreeMap<u32, ProbedIdentity>,
) -> BTreeMap<String, DevicePorts> {
    let mut ports = Vec::new();
    let mut devices = BTreeMap::new();
    for source in coremidi::Sources {
        if source.get_property_boolean("offline").unwrap_or(false) {
            continue;
        }
        if let Some(uid) = source.unique_id()
            && let Some((device, info)) = physical_device_with_info(uid)
        {
            devices.entry(device).or_insert(info);
            ports.push(Port {
                uid,
                physical_device: device,
                name: source.display_name().unwrap_or_default(),
                input: true,
            });
        }
    }
    for destination in coremidi::Destinations {
        if destination.get_property_boolean("offline").unwrap_or(false) {
            continue;
        }
        if let Some(uid) = destination.unique_id()
            && let Some((device, info)) = physical_device_with_info(uid)
        {
            devices.entry(device).or_insert(info);
            ports.push(Port {
                uid,
                physical_device: device,
                name: destination.display_name().unwrap_or_default(),
                input: false,
            });
        }
    }
    inventory::discover_connected(&ports, &devices, probes)
}

fn format_midi_activity_summary(bytes: &[u8]) -> Option<String> {
    let &status = bytes.first()?;
    if !(0x80..0xF8).contains(&status) {
        return None;
    }
    let ch = (status & 0x0F) + 1;
    match status & 0xF0 {
        0x90 if bytes.len() >= 3 && bytes[2] > 0 => {
            Some(format!("Note {} vel {} (ch {ch})", bytes[1], bytes[2]))
        }
        0x80 | 0x90 if bytes.len() >= 3 => Some(format!("Note {} off (ch {ch})", bytes[1])),
        0xB0 if bytes.len() >= 3 => Some(format!("CC {} = {} (ch {ch})", bytes[1], bytes[2])),
        0xC0 if bytes.len() >= 2 => Some(format!("PC {} (ch {ch})", bytes[1] + 1)),
        0xE0 if bytes.len() >= 3 => {
            let bend = (((bytes[2] as i32) << 7) | (bytes[1] as i32)) - 8192;
            Some(format!("Pitch {bend:+} (ch {ch})"))
        }
        0xA0 if bytes.len() >= 3 => Some(format!("PolyAT {} = {} (ch {ch})", bytes[1], bytes[2])),
        0xD0 if bytes.len() >= 2 => Some(format!("Aftertouch {} (ch {ch})", bytes[1])),
        0xF0 => Some(format!("SysEx ({} B)", bytes.len())),
        _ => None,
    }
}

fn record_midi_summary_nonblocking(cache: &MidiSummaryCache, gear_id: &str, bytes: &[u8]) {
    if let Some(summary) = format_midi_activity_summary(bytes)
        && let Ok(mut guard) = cache.try_lock()
    {
        guard.insert(gear_id.to_string(), summary);
    }
}

fn is_gear_idle_for_probe(r: &Runtime, gear_id: &str) -> bool {
    !r.configuring.contains(gear_id)
        && r.broker
            .gears
            .get(gear_id)
            .is_some_and(|g| g.phase == Phase::Off && g.lease.is_none())
}

fn runtime_gear_is_idle(runtime: &Shared, gear_id: &str) -> bool {
    runtime
        .lock()
        .map(|r| is_gear_idle_for_probe(&r, gear_id))
        .unwrap_or(false)
}

/// 誰も排他 Lease しておらず設定中でもない初回物理検出時だけ、短時間・非侵襲で Identity Request と MIDI-CI Discovery/DeviceInfo を問い合わせる。
fn spawn_idle_identify_probe(
    phys_id: u32,
    gear_id: String,
    in_uid: u32,
    out_uid: u32,
    runtime: Shared,
    probe_cache: ProbeCache,
) {
    let _ = thread::Builder::new()
        .name(format!("lnx-probe-{phys_id}"))
        .spawn(move || {
            if !runtime_gear_is_idle(&runtime, &gear_id) {
                return;
            }
            let Ok(client) = Client::new("Lnx identify") else {
                return;
            };
            let Ok(out_port) = client.output_port("Lnx identify out") else {
                return;
            };
            let Some(source) = Source::from_unique_id(in_uid) else {
                return;
            };
            let Some(dest) = Destinations
                .into_iter()
                .find(|d| d.unique_id() == Some(out_uid))
            else {
                return;
            };

            let (tx, rx) = mpsc::channel::<Vec<u8>>();
            let stream = Mutex::new(MidiStream::default());
            let Ok(in_port) = client.input_port("Lnx identify in", move |packets| {
                if let Ok(mut guard) = stream.lock() {
                    for pkt in packets.iter() {
                        if let Ok(msgs) = guard.push(pkt.data()) {
                            for m in msgs {
                                if m.first() == Some(&0xF0) {
                                    let _ = tx.send(m);
                                }
                            }
                        }
                    }
                }
            }) else {
                return;
            };
            if in_port.connect_source(&source).is_err() {
                return;
            }

            if !runtime_gear_is_idle(&runtime, &gear_id) {
                return;
            }
            let our_muid: u32 = 0x04C4_E580 ^ (phys_id & 0x0000_FFFF);
            let id_req = build_identity_request();
            let ci_req = build_midi_ci_discovery(our_muid);
            let _ = out_port.send(&dest, &PacketBuffer::new(0, &id_req));
            let _ = out_port.send(&dest, &PacketBuffer::new(0, &ci_req));

            let mut result = ProbedIdentity::default();
            let mut pe_requested = false;
            let mut deadline = Instant::now() + Duration::from_millis(240);
            while Instant::now() < deadline {
                let wait = deadline.saturating_duration_since(Instant::now());
                let Ok(msg) = rx.recv_timeout(wait) else {
                    break;
                };
                if let Some(id) = parse_identity_reply(&msg) {
                    result.sysex = Some(id);
                }
                if let Some(ev) = parse_midi_ci_event(&msg) {
                    match ev {
                        MidiCiEvent::DiscoveryReply {
                            source_muid,
                            identity,
                            supports_property_exchange,
                        } => {
                            result.midi_ci_muid = Some(source_muid);
                            result.supports_property_exchange = supports_property_exchange;
                            if result.sysex.is_none() {
                                result.sysex = Some(identity);
                            }
                            if supports_property_exchange && !pe_requested {
                                pe_requested = true;
                                if !runtime_gear_is_idle(&runtime, &gear_id) {
                                    break;
                                }
                                let pe_get =
                                    build_midi_ci_get_device_info(our_muid, source_muid, 1);
                                let _ = out_port.send(&dest, &PacketBuffer::new(0, &pe_get));
                                deadline = Instant::now() + Duration::from_millis(220);
                            }
                        }
                        MidiCiEvent::DeviceInfoReply { info, .. } => {
                            result.device_info = Some(info);
                            break;
                        }
                    }
                }
            }

            if (result.sysex.is_some()
                || result.midi_ci_muid.is_some()
                || result.device_info.is_some())
                && let Ok(mut guard) = probe_cache.lock()
            {
                guard.insert(phys_id, result);
            }
        });
}

const SYSEX_SEND_TIMEOUT: Duration = Duration::from_secs(3);
const SYSEX_FLUSH_GRACE: Duration = Duration::from_millis(100);

struct SysExSend {
    request: coremidi_sys::MIDISysexSendRequest,
    _bytes: Vec<u8>,
    done: mpsc::Sender<()>,
}
unsafe extern "C" fn sysex_completed(request: *mut coremidi_sys::MIDISysexSendRequest) {
    // CoreMIDI は成功時に一度だけ callback。Box と byte buffer はそれまで保持する。
    let context = unsafe { Box::from_raw((*request).completionRefCon.cast::<SysExSend>()) };
    let _ = context.done.send(());
}
fn await_sysex_completion(
    completed: &mpsc::Receiver<()>,
    timeout: Duration,
    flush_grace: Duration,
    on_timeout_flush: impl FnOnce(),
) -> anyhow::Result<()> {
    match completed.recv_timeout(timeout) {
        Ok(()) => Ok(()),
        Err(mpsc::RecvTimeoutError::Disconnected) => {
            anyhow::bail!("SysEx completion lost")
        }
        Err(mpsc::RecvTimeoutError::Timeout) => {
            on_timeout_flush();
            match completed.recv_timeout(flush_grace) {
                Ok(()) => Ok(()),
                Err(_) => anyhow::bail!("SysEx completion timed out after {timeout:?}"),
            }
        }
    }
}
fn send_sysex(destination: u32, bytes: Vec<u8>, permit: InFlight) -> anyhow::Result<()> {
    // InFlight permit はスタック上に置き、タイムアウト時でも IoFence を確実に解放する。
    // SysExSend の Box は CoreMIDI が参照するため解放せず、sysex_completed に所有権を委ねる（UAF 防止）。
    let _permit = permit;
    let (done, completed) = mpsc::channel();
    let mut context = Box::new(SysExSend {
        request: coremidi_sys::MIDISysexSendRequest {
            destination,
            data: bytes.as_ptr(),
            bytesToSend: bytes.len() as u32,
            complete: 0,
            reserved: [0; 3],
            completionProc: Some(sysex_completed),
            completionRefCon: std::ptr::null_mut(),
        },
        _bytes: bytes,
        done,
    });
    context.request.completionRefCon = (&mut *context as *mut SysExSend).cast();
    let raw = Box::into_raw(context);
    let status = unsafe { coremidi_sys::MIDISendSysex(&mut (*raw).request) };
    if status != 0 {
        // 失敗時は所有権が OS に渡らず completion は来ない。
        unsafe {
            drop(Box::from_raw(raw));
        }
        anyhow::bail!("MIDISendSysex status {status}");
    }
    await_sysex_completion(
        &completed,
        SYSEX_SEND_TIMEOUT,
        SYSEX_FLUSH_GRACE,
        || unsafe {
            let _ = coremidi_sys::MIDIFlushOutput(destination);
        },
    )
}
fn fault(runtime: &Shared, fence: &IoFence, message: String) {
    runtime
        .lock()
        .expect("runtime mutex poisoned")
        .record_fault(&fence.gear_id, &fence.lease, message);
}
fn output_worker(
    runtime: Shared,
    fence: Arc<IoFence>,
    output: OutputPort,
    receiver: mpsc::Receiver<OutputRequest>,
    finalizers: Finalizers,
    client_id: String,
) {
    while let Ok(message) = receiver.recv() {
        let permit = {
            let r = runtime.lock().expect("runtime mutex poisoned");
            fence.begin(&r.broker)
        };
        let via = if message.completion.is_some() {
            "SendMidi"
        } else {
            "port"
        };
        let Ok(permit) = permit else {
            if trace::enabled() {
                trace::send_line(
                    &fence.gear_id,
                    &client_id,
                    via,
                    "DROP stale lease",
                    &message.bytes,
                );
            }
            if let Some(completion) = message.completion {
                let _ = completion.send(Err("stale_lease".into()));
            }
            continue;
        }; // 古い仮想ポートに溜まった送信は破棄。
        let traced = trace::enabled().then(|| message.bytes.clone());
        // Keep the fence held through success bookkeeping, after the OS callback.
        let _operation = permit.clone();
        let inverse = lnx_gear::keystage::disconnect_after(&message.bytes);
        let disconnect = lnx_gear::keystage::is_disconnect(&message.bytes);
        let result = if message.bytes.first() == Some(&0xf0) {
            raw_endpoint(message.destination)
                .and_then(|destination| send_sysex(destination, message.bytes, permit))
        } else {
            let result = coremidi::Destinations
                .into_iter()
                .find(|d| d.unique_id() == Some(message.destination))
                .ok_or_else(|| anyhow::anyhow!("destination disappeared"))
                .and_then(|destination| {
                    os(output.send(&destination, &PacketBuffer::new(0, &message.bytes)))
                });
            drop(permit);
            result
        };
        if result.is_ok() {
            let mut pending = finalizers.lock().expect("finalizers mutex poisoned");
            if let Some(frame) = inverse {
                pending.insert(message.destination, frame);
            } else if disconnect {
                pending.remove(&message.destination);
            }
        }
        if let Some(bytes) = traced {
            match &result {
                Ok(()) => trace::send_line(&fence.gear_id, &client_id, via, "SENT", &bytes),
                Err(error) => trace::send_line(
                    &fence.gear_id,
                    &client_id,
                    via,
                    &format!("FAIL {error}"),
                    &bytes,
                ),
            }
        }
        if let Err(error) = &result {
            fault(&runtime, &fence, error.to_string());
        }
        if let Some(completion) = message.completion {
            let _ = completion.send(result.map_err(|e| e.to_string()));
        }
    }
}

pub struct NativeBridge {
    runtime: Shared,
    client: Client,
    inputs: Vec<InputPort>,
    sources: Vec<Arc<VirtualSource>>,
    outputs: Vec<VirtualDestination>,
    sender: Option<mpsc::SyncSender<OutputRequest>>,
    worker: Option<thread::JoinHandle<()>>,
    pub fence: Arc<IoFence>,
    pub ports: NativePorts,
    output_sinks: BTreeMap<String, OutputSink>,
    physical_ports: Vec<Port>,
    finalizers: Finalizers,
}
impl NativeBridge {
    pub fn open(
        runtime: Shared,
        gear_id: &str,
        lease: Lease,
        ports: &[Port],
        midi_summaries: MidiSummaryCache,
    ) -> anyhow::Result<Self> {
        let client_id = runtime
            .lock()
            .expect("runtime mutex poisoned")
            .broker
            .client_for_session(&lease.session_id)
            .unwrap_or("unknown")
            .to_owned();
        let client = os(Client::new("Lnx"))?;
        let output = os(client.output_port("Lnx physical output"))?;
        let fence = Arc::new(IoFence::new(gear_id.into(), lease.clone()));
        let (sender, receiver) = mpsc::sync_channel(256);
        let worker_runtime = runtime.clone();
        let worker_fence = fence.clone();
        let finalizers = Arc::new(Mutex::new(BTreeMap::new()));
        let worker_finalizers = finalizers.clone();
        let worker_client = client_id.clone();
        let worker = thread::spawn(move || {
            output_worker(
                worker_runtime,
                worker_fence,
                output,
                receiver,
                worker_finalizers,
                worker_client,
            )
        });
        let mut bridge = Self {
            runtime: runtime.clone(),
            client,
            inputs: vec![],
            sources: vec![],
            outputs: vec![],
            sender: Some(sender),
            worker: Some(worker),
            fence,
            ports: NativePorts::default(),
            output_sinks: BTreeMap::new(),
            physical_ports: ports.to_vec(),
            finalizers,
        };
        for port in ports {
            let name = format!(
                "Lnx/{}/{}/{} | {}",
                client_id, lease.token, port.uid, port.name
            );
            if port.input {
                let source = Source::from_unique_id(port.uid)
                    .ok_or_else(|| anyhow::anyhow!("source disappeared"))?;
                let virtual_source = Arc::new(os(bridge.client.virtual_source(&name))?);
                bridge
                    .ports
                    .inputs
                    .push(virtual_source.display_name().unwrap_or(name));
                let forward = virtual_source.clone();
                let input_runtime = runtime.clone();
                let input_fence = bridge.fence.clone();
                let input_client = client_id.clone();
                let input_port_name = port.name.clone();
                let summary_cache = Arc::clone(&midi_summaries);
                let summary_gear_id = gear_id.to_string();
                let input = os(bridge
                    .client
                    .input_port("Lnx physical input", move |packets| {
                        let permit = {
                            let r = input_runtime.lock().expect("runtime mutex poisoned");
                            input_fence.begin(&r.broker)
                        };
                        // 先に転送し、記録はその後（トレースで遅らせない。記録は結果を書く）
                        let verdict = match permit {
                            // 元の host timestamp / packet 境界をそのまま仮想 source に渡す。
                            Ok(_permit) => match forward.received(packets) {
                                Ok(()) => Cow::Borrowed("FWD"),
                                Err(status) => {
                                    fault(
                                        &input_runtime,
                                        &input_fence,
                                        format!("MIDIReceived status {status}"),
                                    );
                                    Cow::Owned(format!("FAIL MIDIReceived status {status}"))
                                }
                            },
                            Err(_) => Cow::Borrowed("DROP no lease"),
                        };
                        for packet in packets.iter() {
                            record_midi_summary_nonblocking(
                                &summary_cache,
                                &summary_gear_id,
                                packet.data(),
                            );
                        }
                        if trace::enabled() {
                            for packet in packets.iter().filter(|p| trace::keep(p.data())) {
                                trace::port_line(
                                    "dev→app",
                                    &input_fence.gear_id,
                                    &input_client,
                                    &input_port_name,
                                    &verdict,
                                    packet.data(),
                                );
                            }
                        }
                    }))?;
                os(input.connect_source(&source))?;
                bridge.inputs.push(input);
                bridge.sources.push(virtual_source);
            } else {
                let sender = bridge.sender.as_ref().expect("sender exists").clone();
                let output_runtime = runtime.clone();
                let output_fence = bridge.fence.clone();
                let output_client = client_id.clone();
                let output_port_name = port.name.clone();
                let uid = port.uid;
                let mut stream = MidiStream::default();
                let destination = os(bridge.client.virtual_destination(&name, move |packets| {
                    for packet in packets.iter() {
                        match stream.push(packet.data()) {
                            Ok(messages) => {
                                for bytes in messages {
                                    // 記録は送信待ちに積んだ後。bytes は積むと手放すので、オンのときだけ写す
                                    let traced = trace::enabled().then(|| bytes.clone());
                                    if sender
                                        .try_send(OutputRequest {
                                            destination: uid,
                                            bytes,
                                            completion: None,
                                        })
                                        .is_err()
                                    {
                                        if trace::enabled() {
                                            trace::overflow(&output_fence.gear_id, &output_client);
                                        }
                                        fault(
                                            &output_runtime,
                                            &output_fence,
                                            "MIDI output queue overflow; lease stopped".into(),
                                        );
                                        return;
                                    }
                                    if let Some(bytes) = traced {
                                        trace::port_line(
                                            "app→svc",
                                            &output_fence.gear_id,
                                            &output_client,
                                            &output_port_name,
                                            "QUEUE",
                                            &bytes,
                                        );
                                    }
                                }
                            }
                            Err(error) => {
                                fault(&output_runtime, &output_fence, error.to_string());
                                return;
                            }
                        }
                    }
                }))?;
                let display_name = destination.display_name().unwrap_or(name);
                bridge.output_sinks.insert(
                    display_name.clone(),
                    OutputSink {
                        destination: uid,
                        sender: bridge.sender.as_ref().expect("sender exists").clone(),
                    },
                );
                bridge.ports.outputs.push(display_name);
                bridge.outputs.push(destination);
            }
        }
        // MIDI の通り道ができた。トレースの有無に関係なく info に（「どこまで接続が来ているか」の要）
        tracing::info!(
            "{gear_id}: virtual ports opened for {client_id} ({}) | in {:?} | out {:?}",
            lease.token,
            bridge.ports.inputs,
            bridge.ports.outputs
        );
        if trace::enabled() {
            trace::bridge_open(
                gear_id,
                &client_id,
                &lease.token,
                &bridge.ports.inputs,
                &bridge.ports.outputs,
            );
        }
        Ok(bridge)
    }
    fn finish_release(&self, runtime: &Shared) -> anyhow::Result<()> {
        let pending = self
            .finalizers
            .lock()
            .expect("finalizers mutex poisoned")
            .clone();
        for (uid, frame) in pending {
            let permit = {
                let r = runtime.lock().expect("runtime mutex poisoned");
                self.fence.begin_cleanup(&r.broker)?
            };
            // An unplugged endpoint has no reachable connection mode to restore.
            if let Ok(endpoint) = raw_endpoint(uid) {
                send_sysex(endpoint, frame, permit)?;
            }
            self.finalizers
                .lock()
                .expect("finalizers mutex poisoned")
                .remove(&uid);
        }
        self.flush()
    }
    fn flush(&self) -> anyhow::Result<()> {
        for port in self.physical_ports.iter().filter(|p| !p.input) {
            // 抜線済み endpoint は送信先自体が消えている。
            if let Ok(endpoint) = raw_endpoint(port.uid) {
                let status = unsafe { coremidi_sys::MIDIFlushOutput(endpoint) };
                if status != 0 {
                    anyhow::bail!("MIDIFlushOutput status {status}");
                }
            }
        }
        Ok(())
    }
}
impl Drop for NativeBridge {
    fn drop(&mut self) {
        tracing::info!(
            "{}: virtual ports closed ({})",
            self.fence.gear_id,
            self.fence.lease.token
        );
        if trace::enabled() {
            trace::bridge_close(&self.fence.gear_id, &self.fence.lease.token);
        }
        self.inputs.clear();
        self.outputs.clear();
        self.sources.clear();
        self.output_sinks.clear();
        self.sender.take();
        // runtime mutex の外で drop すること。worker は認可時に同じ mutex を取る。
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
        // Graceful service shutdown also disconnects outstanding Keystage modes.
        // The callback signals completion before dropping its permit; bound the wait so a lost OS callback cannot hang shutdown.
        let wait_deadline = Instant::now() + SYSEX_SEND_TIMEOUT;
        while !self.fence.is_idle() && Instant::now() < wait_deadline {
            thread::sleep(Duration::from_millis(1));
        }
        if !self.fence.is_idle() {
            tracing::warn!(
                "{}: IoFence still busy after {:?} during bridge close; continuing shutdown",
                self.fence.gear_id,
                SYSEX_SEND_TIMEOUT
            );
        }
        let needs_finalization = !self
            .finalizers
            .lock()
            .expect("finalizers mutex poisoned")
            .is_empty();
        if needs_finalization && let Err(error) = self.finish_release(&self.runtime) {
            tracing::error!(
                "{}: device finalization failed during close: {error}",
                self.fence.gear_id
            );
        }
    }
}

struct SurfaceMirror {
    _client: Client,
    _inputs: Vec<InputPort>,
    sender: Option<mpsc::SyncSender<Vec<Vec<u8>>>>,
    worker: Option<thread::JoinHandle<()>>,
}

impl Drop for SurfaceMirror {
    fn drop(&mut self) {
        drop(self.sender.take());
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

fn select_surface_ports(ports: &[Port], input: bool) -> Vec<Port> {
    let dir_ports: Vec<_> = ports
        .iter()
        .filter(|p| p.input == input && !p.name.to_lowercase().contains("editor"))
        .cloned()
        .collect();
    let mixer_ports: Vec<_> = dir_ports
        .iter()
        .filter(|p| p.name.to_lowercase().contains("mixer"))
        .cloned()
        .collect();
    if !mixer_ports.is_empty() {
        mixer_ports
    } else {
        dir_ports
    }
}

impl SurfaceMirror {
    fn open(
        console: Arc<ConsoleHub>,
        gear_id: &str,
        ports: &[Port],
        midi_summaries: MidiSummaryCache,
    ) -> anyhow::Result<Self> {
        let client = os(Client::new("Lnx surface"))?;
        let output = os(client.output_port("Lnx surface output"))?;
        let out_uids: Vec<u32> = select_surface_ports(ports, false)
            .into_iter()
            .map(|p| p.uid)
            .collect();
        let (sender, receiver) = mpsc::sync_channel::<Vec<Vec<u8>>>(128);
        let worker = thread::spawn(move || {
            while let Ok(frames) = receiver.recv() {
                let count = frames.len();
                for (idx, bytes) in frames.into_iter().enumerate() {
                    for &uid in &out_uids {
                        if let Some(dest) = coremidi::Destinations
                            .into_iter()
                            .find(|d| d.unique_id() == Some(uid))
                        {
                            let _ = output.send(&dest, &PacketBuffer::new(0, &bytes));
                        }
                    }
                    // 複数ステップのフェーダーランプは 12ms 間隔で滑らかに送出
                    if count > 1 && idx + 1 < count {
                        thread::sleep(std::time::Duration::from_millis(12));
                    }
                }
            }
        });

        let mut inputs = Vec::new();
        for port in select_surface_ports(ports, true) {
            if let Some(source) = Source::from_unique_id(port.uid) {
                let hub = Arc::clone(&console);
                let gid = gear_id.to_string();
                let summary_cache = Arc::clone(&midi_summaries);
                let stream = Mutex::new(MidiStream::default());
                let input = os(client.input_port("Lnx surface input", move |packets| {
                    let mut guard = stream.lock().expect("surface midi stream poisoned");
                    for packet in packets.iter() {
                        if let Ok(msgs) = guard.push(packet.data()) {
                            for msg in msgs {
                                record_midi_summary_nonblocking(&summary_cache, &gid, &msg);
                                hub.observe_hardware_midi(&gid, &msg);
                            }
                        }
                    }
                }))?;
                if os(input.connect_source(&source)).is_ok() {
                    inputs.push(input);
                }
            }
        }

        Ok(Self {
            _client: client,
            _inputs: inputs,
            sender: Some(sender),
            worker: Some(worker),
        })
    }
}

pub struct NativeRuntime {
    runtime: Shared,
    console: Option<Arc<ConsoleHub>>,
    bridges: BTreeMap<String, NativeBridge>,
    surface_mirrors: Arc<Mutex<BTreeMap<String, SurfaceMirror>>>,
    inventory: BTreeMap<String, DevicePorts>,
    midi_summaries: MidiSummaryCache,
    probe_cache: ProbeCache,
    probed_attempted: BTreeSet<u32>,
}
impl Drop for NativeRuntime {
    fn drop(&mut self) {
        {
            let mut r = self.runtime.lock().expect("runtime mutex poisoned");
            let sessions: Vec<_> = r
                .broker
                .gears
                .values()
                .filter_map(|d| d.lease.as_ref().map(|l| l.session_id.clone()))
                .collect();
            for session in sessions {
                r.disconnect(&session);
            }
            r.output_sinks.clear();
            r.native_bindings.clear();
        }
        self.surface_mirrors
            .lock()
            .expect("surface_mirrors poisoned")
            .clear();
        self.bridges.clear();
    }
}
impl NativeRuntime {
    pub fn new(runtime: Shared) -> Self {
        Self::with_console(runtime, None)
    }

    pub fn with_console(runtime: Shared, console: Option<Arc<ConsoleHub>>) -> Self {
        start_notify_thread();
        let surface_mirrors: Arc<Mutex<BTreeMap<String, SurfaceMirror>>> =
            Arc::new(Mutex::new(BTreeMap::new()));
        if let Some(ref hub) = console {
            let mirrors_ref = Arc::clone(&surface_mirrors);
            hub.set_midi_sink(Arc::new(move |gear_id, frames| {
                if let Some(mirror) = mirrors_ref
                    .lock()
                    .expect("surface_mirrors poisoned")
                    .get(gear_id)
                    && let Some(ref tx) = mirror.sender
                {
                    let _ = tx.try_send(frames);
                }
            }));
        }
        Self {
            runtime,
            console,
            bridges: BTreeMap::new(),
            surface_mirrors,
            inventory: BTreeMap::new(),
            midi_summaries: Arc::new(Mutex::new(BTreeMap::new())),
            probe_cache: Arc::new(Mutex::new(BTreeMap::new())),
            probed_attempted: BTreeSet::new(),
        }
    }
    /// service の control loop と別 thread で呼ぶ。CoreMIDI open/close は mutex 外。
    pub fn poll(&mut self) {
        let probes_snapshot = self
            .probe_cache
            .lock()
            .expect("probe_cache poisoned")
            .clone();
        let found = discover_with_probes(&probes_snapshot);
        let active_phys: BTreeSet<u32> = found.values().filter_map(|d| d.physical_device).collect();
        self.probed_attempted
            .retain(|uid| active_phys.contains(uid));
        if let Ok(mut guard) = self.probe_cache.lock() {
            guard.retain(|uid, _| active_phys.contains(uid));
        }

        let mut to_probe: Vec<(u32, String, u32, u32)> = Vec::new();
        {
            let mut r = self.runtime.lock().expect("runtime mutex poisoned");
            if let Ok(mut summaries) = self.midi_summaries.try_lock() {
                for (gid, text) in std::mem::take(&mut *summaries) {
                    r.last_midi_summaries.insert(gid, text);
                }
            }
            let disappeared: Vec<_> = r
                .broker
                .gears
                .keys()
                .filter(|id| !found.contains_key(*id))
                .cloned()
                .collect();
            for id in disappeared {
                let _ = r.broker.set_present(&id, false);
                r.driver_errors.remove(&id);
            }
            // DIN-5 等で Stage 2 SysEx 応答により一時的な未割当 ID からカタログ正規 ID へ昇格した場合、古い未割当 ID を掃除する
            let prev_phys_ids: BTreeMap<u32, String> = self
                .inventory
                .iter()
                .filter_map(|(old_id, d)| d.physical_device.map(|p| (p, old_id.clone())))
                .collect();
            for (new_id, device) in &found {
                if let Some(phys_id) = device.physical_device
                    && let Some(old_id) = prev_phys_ids.get(&phys_id)
                    && old_id != new_id
                    && !found.contains_key(old_id)
                    && r.broker.gears.get(old_id).is_some_and(|g| {
                        !g.present
                            && g.lease.is_none()
                            && g.assignment.revision == 0
                            && g.assignment.client_id.is_none()
                    })
                {
                    let _ = r.forget_gear(old_id);
                }
            }
            for (id, device) in &found {
                if let Some(ref identified) = device.identified {
                    r.upsert_discovered_gear(id, identified, !device.ports.is_empty());
                } else if !r.broker.gears.contains_key(id) {
                    r.broker.add_gear(id, "generic", !device.ports.is_empty());
                }
                // 識別メタデータ (firmware / model 等) の更新だけで Active な bridge / lease を切断しないよう、
                // 物理ポート構成または transport error が変わったときだけ再接続させる。
                let transport_changed = self
                    .inventory
                    .get(id)
                    .is_none_or(|prev| prev.ports != device.ports || prev.error != device.error);
                if transport_changed {
                    if self.bridges.contains_key(id) {
                        let _ = r.broker.set_present(id, false);
                    }
                    if let Some(error) = &device.error {
                        r.driver_errors.insert(id.clone(), error.clone());
                    } else {
                        r.driver_errors.remove(id);
                    }
                }
                let _ = r.broker.set_present(id, !device.ports.is_empty());

                // 未 Lease（Phase::Off）かつ設定中でもない初回検出の物理デバイスのみ 1 ショットで Identity / MIDI-CI プローブを投げる
                if let Some(phys_id) = device.physical_device
                    && !self.probed_attempted.contains(&phys_id)
                    && is_gear_idle_for_probe(&r, id)
                {
                    let in_uid = device.ports.iter().find(|p| p.input).map(|p| p.uid);
                    let out_uid = device.ports.iter().find(|p| !p.input).map(|p| p.uid);
                    if let (Some(in_u), Some(out_u)) = (in_uid, out_uid) {
                        self.probed_attempted.insert(phys_id);
                        to_probe.push((phys_id, id.clone(), in_u, out_u));
                    }
                }
            }
        }
        for (phys_id, gid, in_u, out_u) in to_probe {
            spawn_idle_identify_probe(
                phys_id,
                gid,
                in_u,
                out_u,
                Arc::clone(&self.runtime),
                Arc::clone(&self.probe_cache),
            );
        }
        self.inventory = found;
        let states: Vec<_> = self
            .runtime
            .lock()
            .expect("runtime mutex poisoned")
            .broker
            .gears
            .values()
            .cloned()
            .collect();
        for state in states {
            if state.phase == Phase::Releasing {
                let ready = {
                    let r = self.runtime.lock().expect("runtime mutex poisoned");
                    r.broker.is_quiescent(&state.gear_id)
                        && self
                            .bridges
                            .get(&state.gear_id)
                            .is_none_or(|b| b.fence.is_idle())
                };
                if !ready {
                    continue;
                }
                // CoreMIDI completion may take time. Control requests must stay responsive.
                if let Some(bridge) = self.bridges.get(&state.gear_id)
                    && let Err(error) = bridge.finish_release(&self.runtime)
                {
                    self.runtime
                        .lock()
                        .expect("runtime mutex poisoned")
                        .driver_errors
                        .insert(state.gear_id.clone(), error.to_string());
                    continue;
                }
                let released = {
                    let mut r = self.runtime.lock().expect("runtime mutex poisoned");
                    let result = if let Some(bridge) = self.bridges.get(&state.gear_id) {
                        bridge.fence.drained(&mut r.broker)
                    } else {
                        r.broker.drained(&state.gear_id)
                    };
                    if result.is_ok() {
                        if let Some(binding) = r.native_bindings.remove(&state.gear_id) {
                            for name in binding.ports.outputs {
                                r.output_sinks.remove(&name);
                            }
                        }
                        true
                    } else {
                        false
                    }
                };
                if released {
                    self.bridges.remove(&state.gear_id);
                }
            } else if state.phase == Phase::Active && !self.bridges.contains_key(&state.gear_id) {
                let Some(lease) = state.lease else {
                    continue;
                };
                let native = self
                    .runtime
                    .lock()
                    .expect("runtime mutex poisoned")
                    .native_requested(&lease.session_id);
                if !native {
                    continue;
                }
                let Some(device) = self.inventory.get(&state.gear_id) else {
                    continue;
                };
                match NativeBridge::open(
                    self.runtime.clone(),
                    &state.gear_id,
                    lease.clone(),
                    &device.ports,
                    Arc::clone(&self.midi_summaries),
                ) {
                    Ok(bridge) => {
                        {
                            let mut r = self.runtime.lock().expect("runtime mutex poisoned");
                            r.driver_errors.remove(&state.gear_id);
                            r.output_sinks.extend(bridge.output_sinks.clone());
                            r.native_bindings.insert(
                                state.gear_id.clone(),
                                NativeBinding {
                                    lease,
                                    ports: bridge.ports.clone(),
                                },
                            );
                        }
                        self.bridges.insert(state.gear_id, bridge);
                    }
                    Err(error) => {
                        let message = error.to_string();
                        let mut r = self.runtime.lock().expect("runtime mutex poisoned");
                        if r.driver_errors.get(&state.gear_id) != Some(&message) {
                            tracing::warn!("{}: MIDI bridge open failed: {message}", state.gear_id);
                            r.driver_errors.insert(state.gear_id, message);
                        }
                    }
                }
            }
        }
        // Surface 対応 Gear（l6max 等）の常時双方向 MIDI ミラーを調停（他アプリが Active / Releasing 中は即座に解放）
        if let Some(ref hub) = self.console {
            let managed = hub.managed_gear_ids();
            for gid in managed {
                let state_opt = self
                    .runtime
                    .lock()
                    .expect("runtime mutex poisoned")
                    .broker
                    .gears
                    .get(&gid)
                    .cloned();
                let ports = self
                    .inventory
                    .get(&gid)
                    .map(|d| d.ports.clone())
                    .unwrap_or_default();
                let present = !ports.is_empty();
                let leased_by = state_opt.as_ref().and_then(|s| {
                    if matches!(s.phase, Phase::Active | Phase::Releasing) {
                        Some(
                            s.assignment
                                .client_id
                                .clone()
                                .unwrap_or_else(|| "external".into()),
                        )
                    } else {
                        None
                    }
                });

                if !present || leased_by.is_some() {
                    self.surface_mirrors
                        .lock()
                        .expect("surface_mirrors poisoned")
                        .remove(&gid);
                } else {
                    let already_open = self
                        .surface_mirrors
                        .lock()
                        .expect("surface_mirrors poisoned")
                        .contains_key(&gid);
                    if !already_open
                        && let Ok(mirror) = SurfaceMirror::open(
                            Arc::clone(hub),
                            &gid,
                            &ports,
                            Arc::clone(&self.midi_summaries),
                        )
                    {
                        self.surface_mirrors
                            .lock()
                            .expect("surface_mirrors poisoned")
                            .insert(gid.clone(), mirror);
                    }
                }
                hub.set_hardware_status(&gid, present, leased_by);
            }
        }
        // 挿抜・引き継ぎ完了など、この poll で起きた状態の変化に対して setup 切り替えを積み、info に出す
        {
            let mut r = self.runtime.lock().expect("runtime mutex poisoned");
            r.plan_setup_switches();
            r.log_flow();
        }
    }
}

/// CoreMIDI の通知 thread を立てる（冪等）。**serve の最初の CoreMIDI 呼び出しより前に**呼ぶ。
///
/// CoreMIDI は endpoint 一覧の cache を process 内に持ち、その更新通知を、process で最初に
/// `MIDIClientCreate` した thread の run loop にだけ届ける。run loop の回っていない thread で
/// 列挙だけしていると一覧が凍り、抜いた機材は消えても、差し直した機材が戻らない
/// （2026-10-16 LPD8 mk2、VP PR #1211 で同じ実測。2 番目以降の client では効かない）。
/// そこで専用 thread で最初の client を作り、run loop を回し続ける。client が作れたかを返す
pub fn start_notify_thread() -> bool {
    static STARTED: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *STARTED.get_or_init(|| {
        #[link(name = "CoreFoundation", kind = "framework")]
        unsafe extern "C" {
            fn CFRunLoopRun();
        }
        let (ready, created) = mpsc::sync_channel::<bool>(1);
        let spawned = thread::Builder::new()
            .name("coremidi-notify".into())
            .spawn(move || {
                // この client が通知の宛先。thread の寿命いっぱい持つ（drop すると宛先が消える）
                let client = Client::new("Lnx notify");
                let _ = ready.send(client.is_ok());
                let Ok(_client) = client else { return };
                loop {
                    // SAFETY: 引数なし。この thread の run loop を回すだけ
                    unsafe { CFRunLoopRun() };
                    // source が一時的に無いと即 return しうる。空回りしないよう間を置いて回し直す
                    thread::sleep(std::time::Duration::from_millis(500));
                }
            });
        if let Err(error) = spawned {
            tracing::warn!("CoreMIDI notify thread could not start: {error}; replugged devices will not be seen");
            return false;
        }
        match created.recv_timeout(std::time::Duration::from_secs(2)) {
            Ok(true) => {
                tracing::info!("CoreMIDI notify thread started (replugged devices are picked up)");
                true
            }
            _ => {
                tracing::warn!("CoreMIDI notify thread has no client; replugged devices will not be seen");
                false
            }
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use lnx_protocol::Broker;
    use std::sync::atomic::{AtomicBool, Ordering};

    #[test]
    fn await_sysex_completion_handles_immediate_grace_and_timeout_releasing_fence() {
        // 1. Immediate completion
        let (tx, rx) = mpsc::channel();
        tx.send(()).unwrap();
        let flushed = AtomicBool::new(false);
        await_sysex_completion(
            &rx,
            Duration::from_millis(50),
            Duration::from_millis(50),
            || {
                flushed.store(true, Ordering::SeqCst);
            },
        )
        .unwrap();
        assert!(!flushed.load(Ordering::SeqCst));

        // 2. Completion arrives during flush grace
        let (tx2, rx2) = mpsc::channel();
        let flushed2 = AtomicBool::new(false);
        await_sysex_completion(
            &rx2,
            Duration::from_millis(5),
            Duration::from_millis(50),
            || {
                flushed2.store(true, Ordering::SeqCst);
                let _ = tx2.send(());
            },
        )
        .unwrap();
        assert!(flushed2.load(Ordering::SeqCst));

        // 3. Lost callback times out after flush grace and drops InFlight permit so IoFence becomes idle
        let mut broker = Broker::new("test");
        broker.register_session("s1", "ladyland").unwrap();
        broker.add_gear("key", "keystage", true);
        broker.enable("key", "s1", 0, false).unwrap();
        let lease = broker.gears["key"].lease.clone().unwrap();
        let fence = IoFence::new("key".into(), lease);
        let permit = fence.begin(&broker).unwrap();
        assert!(!fence.is_idle());

        let (_tx3, rx3) = mpsc::channel();
        let flushed3 = AtomicBool::new(false);
        let result = {
            let _permit = permit;
            await_sysex_completion(
                &rx3,
                Duration::from_millis(10),
                Duration::from_millis(10),
                || {
                    flushed3.store(true, Ordering::SeqCst);
                },
            )
        };
        assert!(result.is_err());
        assert!(flushed3.load(Ordering::SeqCst));
        assert!(fence.is_idle());
    }
}
