import { describe, expect, it } from 'vitest';
import type { ShowHost } from './api';
import {
  addCategory, addHashtag, addHost, assignSeat, cleanHexInput, contrastText, draftOf, DEFAULT_SHOW, normalizeHex,
  offCameraNames, removeCategory, removeHost, sameDraft, seatNames, toPayload, validateShow,
} from './showModel';

const draft = () => draftOf(DEFAULT_SHOW);

describe('seats', () => {
  it('names the two framed seats, neutral by default', () => {
    expect(seatNames(DEFAULT_SHOW)).toEqual({ left: 'Host 1', right: 'Host 2' });
    expect(seatNames(null)).toEqual({ left: 'Host 1', right: 'Host 2' });
    expect(seatNames({ hosts: [{ name: 'Ana', seat: 'right' }] })).toEqual({ left: 'Host 1', right: 'Ana' });
  });
  it('lists off-camera hosts in order', () => {
    const hosts = [{ name: 'A', seat: 'left' as const }, { name: 'B', seat: null }, { name: 'C', seat: null }];
    expect(offCameraNames({ hosts })).toEqual(['B', 'C']);
  });
  it('moves the previous holder off camera when a seat is taken', () => {
    const hosts = assignSeat(DEFAULT_SHOW.hosts, 1, 'left');
    expect(hosts.map((h) => h.seat)).toEqual([null, 'left']);
    expect(assignSeat(hosts, 0, null).map((h) => h.seat)).toEqual([null, 'left']);
  });
  it('adds a host on the first free seat, else off camera, up to six', () => {
    let hosts: ShowHost[] = [{ name: 'Host 1', seat: 'left' }];
    hosts = addHost(hosts);
    expect(hosts[1]).toEqual({ name: 'Host 2', seat: 'right' });
    hosts = addHost(hosts);
    expect(hosts[2]).toEqual({ name: 'Host 3', seat: null });
    while (hosts.length < 6) hosts = addHost(hosts);
    expect(addHost(hosts)).toHaveLength(6);
  });
  it('never removes the last host', () => {
    expect(removeHost([{ name: 'A', seat: null }], 0)).toHaveLength(1);
    expect(removeHost(DEFAULT_SHOW.hosts, 0)).toEqual([DEFAULT_SHOW.hosts[1]]);
  });
});

describe('colours', () => {
  it('normalises hex', () => {
    expect(normalizeHex('#ffd60a')).toBe('FFD60A');
    expect(normalizeHex('FFD60')).toBeNull();
    expect(normalizeHex('GGGGGG')).toBeNull();
    expect(cleanHexInput('#ff-d60aXX')).toBe('FFD60A');
  });
  it('picks readable text', () => {
    expect(contrastText('FFFFFF')).toBe('000000');
    expect(contrastText('1C1C1E')).toBe('FFFFFF');
  });
});

describe('chips', () => {
  it('adds categories lowercase, keeps other last, rejects duplicates and long words', () => {
    const r = addCategory(['advice', 'other'], '  Hot Take ');
    expect(r.list).toEqual(['advice', 'hot take', 'other']);
    expect(addCategory(r.list, 'advice').error).toMatch(/already/i);
    expect(addCategory(r.list, 'x'.repeat(21)).error).toMatch(/20/);
    expect(addCategory(['a', 'b', 'c', 'd', 'e', 'f', 'g', 'other'], 'h').error).toMatch(/8/);
    expect(addCategory(r.list, '  ')).toEqual({ list: r.list, error: null });
  });
  it('cannot remove other', () => {
    expect(removeCategory(['a', 'other'], 'other')).toEqual(['a', 'other']);
    expect(removeCategory(['a', 'b', 'other'], 'a')).toEqual(['b', 'other']);
  });
  it('adds hashtags without the hash', () => {
    expect(addHashtag([], '#Growth').list).toEqual(['growth']);
    expect(addHashtag(['growth'], 'growth').error).toMatch(/already/i);
    expect(addHashtag([], 'two words').list).toEqual(['twowords']);
    expect(addHashtag([], 'a-b').error).toBeTruthy();
    expect(addHashtag(Array.from({ length: 10 }, (_, i) => `t${i}`), 'more').error).toMatch(/10/);
  });
});

describe('validateShow', () => {
  it('accepts the defaults', () => {
    expect(validateShow(draft())).toEqual({});
  });
  it('flags names, seats, colours and clip lengths in plain English', () => {
    const d = draft();
    d.name = '  ';
    d.hosts[0].name = '';
    d.hosts[1].seat = 'left';
    d.brand.caption_highlight = 'nope';
    d.ai.about = 'x'.repeat(501);
    d.ai.categories = ['other'];
    d.clips.min_len = 5;
    d.clips.max_len = 5;
    const e = validateShow(d);
    expect(Object.keys(e).sort()).toEqual([
      'ai.about', 'ai.categories', 'brand.caption_highlight', 'clips.max_len', 'clips.min_len', 'hosts.0.name', 'hosts.1.seat', 'name',
    ]);
    expect(e.name).toMatch(/name/i);
  });
  it('limits the longest clip to 120 seconds and the count to 1-15', () => {
    const d = draft();
    d.clips.max_len = 121;
    d.clips.count = 16;
    expect(Object.keys(validateShow(d)).sort()).toEqual(['clips.count', 'clips.max_len']);
  });
  it('requires 1-6 hosts', () => {
    const d = draft();
    d.hosts = [];
    expect(validateShow(d).hosts).toBeTruthy();
    d.hosts = Array.from({ length: 7 }, (_, i) => ({ name: `H${i}`, seat: null }));
    expect(validateShow(d).hosts).toMatch(/6/);
  });
});

describe('payload and dirty state', () => {
  it('trims and upper-cases', () => {
    const d = draft();
    d.name = '  Show ';
    d.brand.caption_color = '#ffffff';
    d.ai.about = ' hi ';
    const p = toPayload(d);
    expect(p.name).toBe('Show');
    expect(p.brand.caption_color).toBe('FFFFFF');
    expect(p.ai.about).toBe('hi');
  });
  it('detects unsaved changes', () => {
    const a = draft();
    const b = draft();
    expect(sameDraft(a, b)).toBe(true);
    b.clips.count = 9;
    expect(sameDraft(a, b)).toBe(false);
  });
});
