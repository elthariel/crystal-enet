#
# Main module for ENet
#

require "./lib_enet"

macro event_handler(name)
  def on_{{name.id}}(event)
    puts "Received a {{name}} event. Override #on_{{name.id}} to handle it"
  end
end

macro event_type_query(name)
  def {{name.id}}?
    event_type == {{name}}
  end
end

module ENet
  class Error < Exception
  end

  class FunctionError < Error
    def initialize(fun_name : String, msg : String = "error")
      super "#{fun_name}: #{msg}"
    end
  end

  class NullPointerError < Error
  end

  def self.init
    if LibENet.enet_initialize != 0
      raise FunctionError.new("enet_initialize")
    end
  end

  def self.deinit
    LibENet.enet_deinitialize
  end

  def self.version : String
    raw_version = LibENet.enet_linked_version
    major = (raw_version & 0xFF0000) >> 16
    minor = (raw_version & 0xFF00) >> 8
    patch = raw_version & 0xFF

    "#{major}.#{minor}.#{patch}"
  end

  # Address
  class Address
    def initialize(host : String, port : UInt16)
      @addr = LibENet::Address.new

      self.ip = host
      self.port = port
    end

    def initialize(host_and_port : String)
      @addr = LibENet::Address.new

      split = host_and_port.split(":")
      raise "Use host:port format when creating an Address" if split.size != 2

      self.ip = split[0]
      self.port = split[1].to_u16

      puts "New address: #{to_s}"
    end

    def initialize(other : LibENet::Address)
      @addr = other
    end

    def port
      @addr.port
    end

    def port=(value)
      @addr.port = value
    end

    def ip
      net_ip = @addr.host.dup
      bytes = pointerof(net_ip).as(UInt8*).to_slice(4)
      bytes.join(".")
    end

    def ip=(value : String)
      LibENet.enet_address_set_host(pointerof(@addr), value.to_unsafe)
    end

    def to_s
      "#{ip}:#{port}"
    end

    def to_unsafe
      pointerof(@addr)
    end
  end

  # Channel
  class Channel
    def initialize(peer : Peer, channel : UInt8)
      @peer = peer
      @channel = channel
    end

    def send(*args)
      packet = Packet.new *args
      send packet
    end

    def send(packet : Packet)
      # Once a packet is sent, LibENet own it and will free it
      packet.disown!

      # Send the packet
      LibENet.enet_peer_send(@peer, @channel, packet) == 0
    end

    def receive
      packet = LibENet.enet_peer_receive(@peer, @channel)

      Packet.new packet unless packet.null?
    end
  end

  class Packet
    alias Flag = LibENet::PacketFlag

    def initialize(ptr : Void*, size : LibC::SizeT,
                   flags : UInt32 = Flag::Reliable.value)
      @owned = true
      @packet = LibENet.enet_packet_create(ptr, size, flags)

      raise NullPointerError.new if @packet.null?
    end

    def initialize(bytes : Bytes, flags : UInt32 = Flag::Reliable.value)
      initialize(bytes.to_unsafe.as(Void*), bytes.size.to_u64, flags)
    end

    def initialize(str : String, flags : UInt32 = Flag::Reliable.value)
      initialize(str.to_slice, flags)
    end

    def initialize(packet : LibENet::Packet*, owned = true)
      @owned = owned
      @packet = packet
      raise NullPointerError.new if @packet.null?
    end

    def finalize
      LibENet.enet_packet_destroy(@packet) if @owned
    end

    def size
      @packet.value.size
    end

    def bytes
      Bytes.new(@packet.value.data, @packet.value.size)
    end

    def flag_enable(flag)
      @packet.value.flags |= flag
    end

    def flag_disable(flag)
      @packet.value.flags &= flag
    end

    def owned?
      @owned
    end

    def own!
      @onwed = true
    end

    def disown!
      @owned = false
    end

    def to_unsafe
      @packet
    end
  end

  class Peer
    def initialize(peer_ptr : LibENet::Peer*)
      @peer = peer_ptr
      raise ENet::NullPointerError.new if @peer.null?
    end

    #
    # Library functions calls
    #
    def ping
      LibENet.enet_peer_ping(@peer)
    end

    def ping_interval(interval)
      LibENet.enet_peer_ping_interval(@peer, interval)
    end

    def timeout(limit, min, max)
      LibENet.enet_peer_timeout(@peer, limit, min, max)
    end

    def disconnect(code)
      LibENet.enet_peer_disconnect(@peer, code)
    end

    def disconnect_later(code)
      LibENet.enet_peer_disconnect_later(@peer, code)
    end

    def disconnect_now(code)
      LibENet.enet_peer_disconnect_now(@peer, code)
    end

    def reset!
      LibENet.enet_peer_reset(@peer)
    end

    def channel(id : UInt8 = 0)
      Channel.new(self, id)
    end

    #
    # Accessors
    #
    def address
      Address.new(@peer.value.address)
    end

    def state
      case @peer.value.state
      when LibENet::PeerState::Disconnected
        :disconnected
      when LibENet::PeerState::Connecting
        :connecting
      when LibENet::PeerState::AckConnect
        :ack_connect
      when LibENet::PeerState::ConnectionPending
        :connection_pending
      when LibENet::PeerState::ConnectionSucceeded
        :connection_succeeded
      when LibENet::PeerState::Connected
        :connected
      when LibENet::PeerState::DisconnectLater
        :disconnect_later
      when LibENet::PeerState::AckDisconnect
        :ack_disconnect
      when LibENet::PeerState::Zombie
        :zombie
      end
    end

    def to_s
      "Peer:#{address}:#{state}"
    end

    def hexdump
      bytes = @peer.as(UInt8*).to_slice(sizeof(typeof(LibENet::Peer)))
      bytes.hexdump
    end

    def to_unsafe
      @peer
    end
  end

  class Host
    def initialize(bind_addr : Address? = nil,
                   peers : UInt32 = 32_u32,
                   channels : UInt32 = 32_u32,
                   down_bandwidth : UInt32 = 64_u32 * 1024 / 8,
                   up_bandwidth : UInt32 = 16_u32 * 1024 / 8)
      @addr = bind_addr
      @peers = peers
      @channels = channels
      @down_bandwidth = down_bandwidth
      @up_bandwidth = up_bandwidth

      if bind_addr.nil?
        addr = Pointer(LibENet::Address).null
      else
        addr = bind_addr.to_unsafe
      end
      @host = LibENet.enet_host_create(addr, peers, channels,
        down_bandwidth, up_bandwidth)
      raise NullPointerError.new("enet_host_create") if @host.null?
    end

    def flush
      LibENet.enet_host_flush(@host)
    end

    def service(timeout = 1000, &)
      result = LibENet.enet_host_service(@host, out event, timeout)
      unless event.peer.null?
        # puts event.peer.value.inspect
      end

      yield ENet::Event.new(pointerof(event))
      result > 0
    end

    def connect(address : Address,
                channels : LibC::SizeT = 32_u64,
                data : UInt32 = 0_u32) : Peer
      res = LibENet.enet_host_connect(@host, address, channels, data)

      raise NullPointerError.new("enet_host_connect") if res.null?
      Peer.new res
    end

    def finalize
      LibENet.enet_host_destroy(@host)
      @host = Pointer(LibENet::Host).null
    end

    def to_unsafe
      @host
    end
  end

  abstract class HostServiceLoop
    @running = false

    def initialize(bind_addr : String?,
                   max_peers : UInt32,
                   max_chans : UInt32,
                   down_bw : UInt32,
                   up_bw : UInt32)
      if bind_addr.nil?
        addr = nil
      else
        addr = Address.new bind_addr
      end
      @host = Host.new(addr, max_peers, max_chans, down_bw, up_bw)
    end

    def running?
      @running
    end

    def stop
      @running = false
    end

    def timeout
      500
    end

    def run
      @running = true

      puts "ENet main loop starting..."

      while @running
        @host.service(timeout) do |event|
          # peer = event.peer

          on_event(event)
          case event.event_type
          when :connect
            on_connect(event)
          when :disconnect
            on_disconnect(event)
          when :receive
            on_receive(event)
          when :none
            on_none(event)
          end
        end
      end
    end

    # Called for every event (event the :none event)
    abstract def on_event(event)
    abstract def on_connect(event)
    abstract def on_disconnect(event)
    abstract def on_receive(event)
    abstract def on_none(event)
  end

  class Server < HostServiceLoop
    def on_event(event)
    end

    def on_none(event)
      puts "No event received within #{timeout}ms (#on_none). Retrying..."
    end

    event_handler :connect
    event_handler :disconnect
    event_handler :receive
  end

  class Event
    def initialize(event_ptr : LibENet::Event*)
      @event = event_ptr

      raise NullPointerError.new if @event.null?
    end

    def peer : (Peer | Nil)
      Peer.new @event.value.peer unless @event.value.peer.null?
    end

    def channel_id
      @event.value.channel_id
    end

    def code
      @event.value.data
    end

    def event_type
      case @event.value.type
      when LibENet::EventType::None
        :none
      when LibENet::EventType::Connect
        :connect
      when LibENet::EventType::Disconnect
        :disconnect
      when LibENet::EventType::Receive
        :receive
      end
    end

    def to_s
      "Event##{event_type}:#{channel_id}:#{code}"
    end

    event_type_query :none
    event_type_query :connect
    event_type_query :disconnect
    event_type_query :receive
  end

  class Client < HostServiceLoop
    alias State = LibENet::PeerState

    @peer = uninitialized Peer
    @connected = false

    def initialize(address : String,
                   peers : UInt32 = 32_u32,
                   channels : UInt32 = 32_u32,
                   down_bw : UInt32 = 64_u32 * 1024 / 8,
                   up_bw : UInt32 = 16_u32 * 1024 / 8)
      super nil, peers, channels, down_bw, up_bw

      addr = Address.new(address)
      peer = @host.connect(addr, channels.to_u64)
      if peer.nil?
        raise NullPointerError.new "Host.connect"
      else
        @peer = peer
      end
    end

    def connected?
      @connected
    end

    def on_event(event)
    end

    def on_connect(event)
      puts "ENet::Client: Connection established."
      @connected = true
    end

    def on_disconnect(event)
      puts "ENet::Client: Connection closed."
      @connected = false
    end

    def on_receive(event)
      puts "Received data from server. Handle it by overriding #on_receive"
    end

    def on_none(event)
    end

    def channel(id)
      @peer.channel(id)
    end
  end
end
