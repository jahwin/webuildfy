import { BeforeApplicationShutdown, Injectable } from '@nestjs/common';
import { Server } from 'node:http';
import { WebSocket, WebSocketServer } from 'ws';

type Role = 'mac' | 'iphone' | 'preview-mac' | 'preview-iphone';
type PreviewSession = { id: string; ready: boolean; offerSent: boolean; answerSent: boolean };
type Project = { id: string; name: string; thumbnail?: string };
type Space = Project & { projects: Project[] };
type Room = {
  mac?: WebSocket;
  snapshot?: string;
  viewers: Set<WebSocket>;
  previewMac?: WebSocket;
  previewPhone?: WebSocket;
  preview?: PreviewSession;
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null;
}

function entry(value: unknown): Project {
  if (!isRecord(value) || typeof value.id !== 'string' || !value.id ||
      typeof value.name !== 'string' || !value.name.trim()) {
    throw new Error('Invalid catalog entry');
  }
  const thumbnail = value.thumbnail;
  return {
    id: value.id,
    name: value.name,
    thumbnail: typeof thumbnail === 'string' && thumbnail.length > 0 &&
      thumbnail.length <= 32 * 1024 && thumbnail.length % 4 === 0 &&
      /^[A-Za-z0-9+/]+={0,2}$/.test(thumbnail) ? thumbnail : undefined,
  };
}

function catalog(message: unknown): Space[] {
  if (!isRecord(message) || message.type !== 'catalog' || !Array.isArray(message.spaces)) {
    throw new Error('Invalid catalog snapshot');
  }

  const spaceIds = new Set<string>();
  const projectIds = new Set<string>();
  return message.spaces.map((value: unknown) => {
    const space = entry(value);
    if (!isRecord(value) || !Array.isArray(value.projects) || spaceIds.has(space.id)) {
      throw new Error('Invalid space');
    }
    spaceIds.add(space.id);
    const projects = value.projects.map((item: unknown) => {
      const project = entry(item);
      if (projectIds.has(project.id)) throw new Error('Duplicate project ID');
      projectIds.add(project.id);
      return project;
    });
    return { ...space, projects };
  });
}

@Injectable()
export class CatalogRelay implements BeforeApplicationShutdown {
  private readonly sockets = new WebSocketServer({ noServer: true, maxPayload: 1024 * 1024 });
  private readonly rooms = new Map<string, Room>();
  private readonly alive = new Set<WebSocket>();
  private heartbeat?: NodeJS.Timeout;

  attach(server: Server): void {
    server.on('upgrade', (request, stream, head) => {
      const role = request.url === '/catalog/mac' ? 'mac'
        : request.url === '/catalog/iphone' ? 'iphone'
        : request.url === '/preview/mac' ? 'preview-mac'
        : request.url === '/preview/iphone' ? 'preview-iphone' : undefined;
      const roomKey = /^Bearer ([a-f0-9]{64})$/.exec(request.headers.authorization ?? '')?.[1];
      if (!role || !roomKey) {
        stream.end('HTTP/1.1 401 Unauthorized\r\nConnection: close\r\n\r\n');
        return;
      }

      const existing = this.rooms.get(roomKey);
      if ((!existing && this.rooms.size >= 64) ||
          (role === 'mac' && existing?.mac) ||
          (role === 'iphone' && (existing?.viewers.size ?? 0) >= 8) ||
          (role === 'preview-mac' && existing?.previewMac) ||
          (role === 'preview-iphone' && existing?.previewPhone)) {
        stream.end('HTTP/1.1 409 Conflict\r\nConnection: close\r\n\r\n');
        return;
      }

      this.sockets.handleUpgrade(request, stream, head, (socket) => {
        const room = existing ?? { viewers: new Set<WebSocket>() };
        this.rooms.set(roomKey, room);
        this.connect(socket, role, roomKey, room);
      });
    });

    this.heartbeat = setInterval(() => {
      for (const socket of this.sockets.clients) {
        if (!this.alive.delete(socket)) socket.terminate();
        else if (socket.readyState === WebSocket.OPEN) socket.ping();
      }
    }, 15_000);
    this.heartbeat.unref();
  }

  beforeApplicationShutdown(): void {
    clearInterval(this.heartbeat);
    for (const socket of this.sockets.clients) socket.terminate();
    this.sockets.close();
  }

  private connect(socket: WebSocket, role: Role, roomKey: string, room: Room): void {
    this.alive.add(socket);
    socket.on('pong', () => this.alive.add(socket));
    socket.on('error', () => socket.terminate());
    socket.on('close', () => {
      this.alive.delete(socket);
      room.viewers.delete(socket);
      if (socket === room.mac) {
        room.mac = undefined;
        room.snapshot = undefined;
        this.publish(room, '{"type":"waiting"}');
      }
      if (socket === room.previewMac) {
        room.previewMac = undefined;
        this.endPreview(room, room.previewPhone, 'The Mac disconnected.');
      }
      if (socket === room.previewPhone) {
        room.previewPhone = undefined;
        this.endPreview(room, room.previewMac);
      }
      if (!room.mac && room.viewers.size === 0 && !room.previewMac && !room.previewPhone) {
        this.rooms.delete(roomKey);
      }
    });

    if (role === 'preview-mac' || role === 'preview-iphone') {
      if (role === 'preview-mac') room.previewMac = socket;
      else room.previewPhone = socket;
      socket.on('message', (raw, binary) => {
        try {
          if (binary || raw.toString().length > 128 * 1024) throw new Error('Invalid signal');
          const message: unknown = JSON.parse(raw.toString());
          this.previewSignal(room, role, message);
          this.alive.add(socket);
        } catch {
          socket.close(1008, 'Invalid preview signal');
        }
      });
      return;
    }

    if (role === 'iphone') {
      room.viewers.add(socket);
      socket.send(room.snapshot ?? '{"type":"waiting"}');
      socket.on('message', () => socket.close(1008, 'Catalog is read-only'));
      return;
    }

    room.mac = socket;
    let supportsKeepalive = false;
    socket.on('message', (raw, binary) => {
      try {
        if (binary) throw new Error('Expected JSON');
        const message = raw.toString();
        if (message !== '{"type":"catalog-unchanged"}' || !supportsKeepalive || !room.snapshot) {
          const payload: unknown = JSON.parse(message);
          const spaces = catalog(payload);
          supportsKeepalive = isRecord(payload) && payload.keepalive === true;
          const snapshot = JSON.stringify({ type: 'catalog', spaces });
          if (snapshot !== room.snapshot) {
            room.snapshot = snapshot;
            this.publish(room, snapshot);
          }
        }
        this.alive.add(socket);
        socket.send(supportsKeepalive ? '{"type":"accepted","keepalive":true}' : '{"type":"accepted"}');
      } catch {
        socket.close(1008, 'Invalid catalog');
      }
    });
  }

  private previewSignal(room: Room, role: 'preview-mac' | 'preview-iphone', message: unknown): void {
    if (!isRecord(message) || typeof message.id !== 'string' ||
        !/^[0-9a-f-]{36}$/i.test(message.id)) throw new Error('Invalid session');

    const { id, type, sdp, projectId, detail } = message;
    if (role === 'preview-iphone' && type === 'open') {
      if (room.preview || typeof projectId !== 'string' || !/^[1-9][0-9]{0,18}$/.test(projectId)) {
        throw new Error('Invalid project');
      }
      if (room.previewMac?.readyState !== WebSocket.OPEN) {
        this.sendSignal(room.previewPhone, { type: 'ended', id, detail: 'The Mac is not sharing its preview.' });
        return;
      }
      room.preview = { id, ready: false, offerSent: false, answerSent: false };
      this.sendSignal(room.previewMac, { type, id, projectId });
      return;
    }

    const session = room.preview;
    // Late messages from a closed session must never reach a new viewer.
    if (session?.id !== id) return;
    if (role === 'preview-mac' && type === 'ready' && !session.ready) {
      const ice = this.previewIceServer(message.ice);
      let iceServers: object[] | undefined;
      if (message.iceServers !== undefined) {
        if (!Array.isArray(message.iceServers) || message.iceServers.length > 8) {
          throw new Error('Invalid ICE server list');
        }
        iceServers = message.iceServers.map(value => {
          const server = this.previewIceServer(value);
          if (!server) throw new Error('Invalid ICE server');
          return server;
        });
      }
      session.ready = true;
      this.sendSignal(room.previewPhone, { type, id, ice, iceServers });
    } else if (role === 'preview-iphone' && type === 'offer' && session.ready && !session.offerSent &&
        typeof sdp === 'string' && sdp.startsWith('v=0')) {
      session.offerSent = true;
      this.sendSignal(room.previewMac, { type, id, sdp });
    } else if (role === 'preview-mac' && type === 'answer' && session.offerSent && !session.answerSent &&
        typeof sdp === 'string' && sdp.startsWith('v=0')) {
      session.answerSent = true;
      this.sendSignal(room.previewPhone, { type, id, sdp });
    } else if (role === 'preview-mac' && type === 'status' && typeof detail === 'string' && detail.length <= 256) {
      this.sendSignal(room.previewPhone, { type, id, detail });
    } else if (role === 'preview-mac' && type === 'frame' && session.answerSent) {
      this.sendSignal(room.previewPhone, { type, id });
    } else if (role === 'preview-iphone' && session.ready &&
        (type === 'coding-send' || type === 'coding-stop' || type === 'coding-approval' || type === 'project-close')) {
      const { commandId, prompt, runId, approvalId, decision } = message;
      if (!this.isCommandId(commandId)) throw new Error('Invalid coding command ID');
      if (type === 'coding-send' && typeof prompt === 'string' && prompt.trim() &&
          Buffer.byteLength(prompt) <= 16 * 1024) {
        this.sendSignal(room.previewMac, { type, id, commandId, prompt });
      } else if (type === 'coding-stop' && typeof runId === 'string' && runId.length > 0 && runId.length <= 256) {
        this.sendSignal(room.previewMac, { type, id, commandId, runId });
      } else if (type === 'coding-approval' && this.isCommandId(approvalId) &&
          (decision === 'approve' || decision === 'decline')) {
        this.sendSignal(room.previewMac, { type, id, commandId, approvalId, decision });
      } else if (type === 'project-close') {
        this.sendSignal(room.previewMac, { type, id, commandId });
      } else {
        throw new Error('Invalid coding command');
      }
    } else if (role === 'preview-mac' && type === 'coding-state' && session.ready && isRecord(message.coding)) {
      this.sendSignal(room.previewPhone, { type, id, coding: message.coding });
    } else if (role === 'preview-mac' && type === 'coding-reply' && this.isCommandId(message.commandId) &&
        typeof message.ok === 'boolean') {
      this.sendSignal(room.previewPhone, {
        type, id, commandId: message.commandId, ok: message.ok,
        detail: typeof detail === 'string' ? detail.slice(0, 1024) : undefined,
      });
    } else if (role === 'preview-mac' && type === 'video-error' && typeof detail === 'string' && detail.length <= 256) {
      this.sendSignal(room.previewPhone, { type, id, detail });
    } else if (session.ready && ((role === 'preview-iphone' && type === 'voice-request') ||
        (role === 'preview-mac' && type === 'voice-reply')) &&
        this.isCommandId(message.commandId) && typeof message.box === 'string' &&
        message.box.length >= 40 && message.box.length <= 120 * 1024 &&
        /^[A-Za-z0-9+/]+={0,2}$/.test(message.box)) {
      this.sendSignal(role === 'preview-mac' ? room.previewPhone : room.previewMac, {
        type, id, commandId: message.commandId, box: message.box,
      });
    } else if (role === 'preview-mac' && type === 'ended') {
      this.endPreview(room, room.previewPhone, typeof detail === 'string' ? detail.slice(0, 256) : undefined);
    } else {
      throw new Error('Unexpected preview signal');
    }
  }

  private isCommandId(value: unknown): value is string {
    return typeof value === 'string' && /^[0-9a-f-]{36}$/i.test(value);
  }

  private previewIceServer(value: unknown): object | undefined {
    if (value === undefined) return undefined;
    if (!isRecord(value) || typeof value.urls !== 'string' || value.urls.length > 512 ||
        !/^(?:stun|stuns|turn|turns):\S+$/.test(value.urls)) throw new Error('Invalid ICE server');
    if (value.urls.startsWith('turn')) {
      if (typeof value.username !== 'string' || value.username.length > 256 || !value.username ||
          typeof value.credential !== 'string' || value.credential.length > 512 || !value.credential) {
        throw new Error('Invalid TURN credentials');
      }
      return { urls: value.urls, username: value.username, credential: value.credential };
    }
    return { urls: value.urls };
  }

  private endPreview(room: Room, peer?: WebSocket, detail?: string): void {
    if (!room.preview) return;
    this.sendSignal(peer, { type: 'ended', id: room.preview.id, detail });
    room.preview = undefined;
  }

  private sendSignal(socket: WebSocket | undefined, signal: object): void {
    if (socket?.readyState === WebSocket.OPEN) socket.send(JSON.stringify(signal));
  }

  private publish(room: Room, message: string): void {
    for (const socket of room.viewers) {
      if (socket.readyState !== WebSocket.OPEN) continue;
      if (socket.bufferedAmount > 1024 * 1024) socket.terminate();
      else socket.send(message);
    }
  }
}
