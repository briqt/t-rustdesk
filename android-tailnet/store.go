package main

import (
	"crypto/aes"
	"crypto/cipher"
	"encoding/base64"
	"path/filepath"

	"tailscale.com/ipn"
	"tailscale.com/ipn/store"
	"tailscale.com/types/logger"
)

type sealedStore struct {
	backing ipn.StateStore
	cipher  cipher.AEAD
}

func stateStore(dir, encoded string) (ipn.StateStore, error) {
	key, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	gcm, err := cipher.NewGCMWithRandomNonce(block)
	if err != nil {
		return nil, err
	}
	backing, err := store.NewFileStore(logger.Discard, filepath.Join(dir, "node.json"))
	if err != nil {
		return nil, err
	}
	return &sealedStore{backing, gcm}, nil
}
func (s *sealedStore) ReadState(k ipn.StateKey) ([]byte, error) {
	v, err := s.backing.ReadState(k)
	if err != nil {
		return nil, err
	}
	return s.cipher.Open(nil, nil, v, []byte(k))
}
func (s *sealedStore) WriteState(k ipn.StateKey, v []byte) error {
	if v != nil {
		v = s.cipher.Seal(nil, nil, v, []byte(k))
	}
	return s.backing.WriteState(k, v)
}
